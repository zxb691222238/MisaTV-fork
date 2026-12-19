// 01C-1 成员迁移演练（内存模拟；尚未接入真实存储/启动/AppState）。
//
// 模拟内容：旧数据 -> 候选代 -> 校验 -> 唯一生效指针；支持在指定步骤失败后重启。
// 非模拟内容：这里的存储全部是进程内 Map，不代表真实磁盘/断电语义。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../models/viewer_identity.dart';

/// 候选数据顶层字段白名单（只含白名单个人字段，不复制整份偏好或账号）。
const Set<String> kViewerDataCandidateKeys = {
  'schema',
  'generation',
  'viewerId',
  'sourceVersion',
  'sourceDigest',
  'records',
  'tombstones',
  'counts',
  'quarantined',
};

const String kViewerDataSchema = 'viewer-data/v1';

enum MigrationFailurePoint {
  none,
  writeInterrupted,
  writeReturnedFalse,
  diskFull,
  verifyFailed,
  crashBeforePointerSwitch,
  crashAfterPointerSwitch,
  activeAndRecoveryCorrupted,
  pointerDamagedAfterCommit,
  sourceChangedIgnored,
  readError,
  commitMarkerWriteFailed,
}

class LegacyMigrationRecord {
  const LegacyMigrationRecord({
    required this.legacyKey,
    required this.name,
    required this.updatedAtMs,
    required this.positionMs,
    required this.durationMs,
    this.version,
    this.order = 0,
    this.payload,
  });

  final String legacyKey;
  final String name;
  final int updatedAtMs;
  final int positionMs;
  final int durationMs;

  /// 完整同步版本串（含时间+事件 ID），同毫秒不同事件也按完整版本比较。
  final String? version;

  /// 旧端原始顺序（删除顺序/列表顺序）。
  final int order;

  /// 业务字段完整载荷（白名单个人数据；不含凭据）。
  final Map<String, dynamic>? payload;

  Map<String, dynamic> toJson() => {
    'legacyKey': legacyKey,
    'name': name,
    'updatedAtMs': updatedAtMs,
    'positionMs': positionMs,
    'durationMs': durationMs,
    if (version != null && version!.isNotEmpty) 'version': version,
    if (order != 0) 'order': order,
    if (payload != null) 'payload': payload,
  };

  static LegacyMigrationRecord? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final legacyKey = map['legacyKey'];
    final name = map['name'];
    final updatedAtMs = map['updatedAtMs'];
    final positionMs = map['positionMs'];
    final durationMs = map['durationMs'];
    final version = map['version'];
    final order = map['order'];
    final payload = map['payload'];
    if (legacyKey is! String || legacyKey.isEmpty) return null;
    if (name is! String) return null;
    if (updatedAtMs is! int || positionMs is! int || durationMs is! int) {
      return null;
    }
    if (version != null && version is! String) return null;
    if (order != null && order is! int) return null;
    if (payload != null && payload is! Map) return null;
    return LegacyMigrationRecord(
      legacyKey: legacyKey,
      name: name,
      updatedAtMs: updatedAtMs,
      positionMs: positionMs,
      durationMs: durationMs,
      version: version is String ? version : null,
      order: order is int ? order : 0,
      payload: payload is Map ? Map<String, dynamic>.from(payload) : null,
    );
  }

  Map<String, dynamic> toComparisonJson() => {
    'legacyKey': legacyKey,
    'name': name,
    'updatedAtMs': updatedAtMs,
    'positionMs': positionMs,
    'durationMs': durationMs,
    if (version != null) 'version': version,
    if (order != 0) 'order': order,
    if (payload != null) 'payload': payload,
  };
}

class LegacyTombstone {
  const LegacyTombstone({
    required this.legacyKey,
    required this.deletedAtMs,
    this.version,
    this.order = 0,
  });

  final String legacyKey;
  final int deletedAtMs;

  /// 完整删除版本串（例如 `时间|设备:计数`）。
  final String? version;
  final int order;

  Map<String, dynamic> toJson() => {
    'legacyKey': legacyKey,
    'deletedAtMs': deletedAtMs,
    if (version != null && version!.isNotEmpty) 'version': version,
    if (order != 0) 'order': order,
  };

  static LegacyTombstone? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final legacyKey = map['legacyKey'];
    final deletedAtMs = map['deletedAtMs'];
    final version = map['version'];
    final order = map['order'];
    if (legacyKey is! String || legacyKey.isEmpty || deletedAtMs is! int) {
      return null;
    }
    if (version != null && version is! String) return null;
    if (order != null && order is! int) return null;
    return LegacyTombstone(
      legacyKey: legacyKey,
      deletedAtMs: deletedAtMs,
      version: version is String ? version : null,
      order: order is int ? order : 0,
    );
  }
}

/// 旧端个人数据（合成样本）。[nonPersonal] 含凭据/设备设置等，不进入候选。
class LegacySourceData {
  const LegacySourceData({
    required this.sourceVersion,
    this.records = const [],
    this.tombstones = const [],
    this.clearAtMs,
    this.clearVersion,
    this.clearScopePrefix = '',
    this.nonPersonal = const {},
  });

  final int sourceVersion;
  final List<LegacyMigrationRecord> records;
  final List<LegacyTombstone> tombstones;

  /// 整库清空时间（可空）；与删除标记一样按版本/时间比较，不按到达顺序。
  final int? clearAtMs;

  /// 整库清空的完整版本串（含事件 ID，用于同毫秒不同事件排序）。
  final String? clearVersion;

  /// 清空作用范围前缀（空 = 整库）；LocalStore 快照适配时仅作用于历史类键。
  final String clearScopePrefix;

  /// 非白名单数据（例如网盘 Cookie、设备开关）；只用于验证不会被复制。
  final Map<String, dynamic> nonPersonal;

  int _compareRecordOrder(LegacyMigrationRecord a, LegacyMigrationRecord b) {
    if (a.order != b.order) return a.order.compareTo(b.order);
    return a.legacyKey.compareTo(b.legacyKey);
  }

  int _compareTombOrder(LegacyTombstone a, LegacyTombstone b) {
    if (a.order != b.order) return a.order.compareTo(b.order);
    return a.legacyKey.compareTo(b.legacyKey);
  }

  Map<String, dynamic> toPersonalJson() {
    final sortedRecords = records.toList()..sort(_compareRecordOrder);
    final sortedTombstones = tombstones.toList()..sort(_compareTombOrder);
    return {
      'sourceVersion': sourceVersion,
      'records': sortedRecords.map((e) => e.toJson()).toList(),
      'tombstones': sortedTombstones.map((e) => e.toJson()).toList(),
      if (clearAtMs != null) 'clearAtMs': clearAtMs,
      if (clearVersion != null && clearVersion!.isNotEmpty)
        'clearVersion': clearVersion,
      if (clearScopePrefix.isNotEmpty) 'clearScopePrefix': clearScopePrefix,
    };
  }

  /// 幂等依据：源数据版本 + 白名单内容的规范摘要。
  String get digest =>
      sha256.convert(utf8.encode(canonicalJson(toPersonalJson()))).toString();

  static int _compareVersion(String a, String b) {
    final sepA = a.indexOf('|');
    final sepB = b.indexOf('|');
    final headA = sepA >= 0 ? a.substring(0, sepA) : a;
    final headB = sepB >= 0 ? b.substring(0, sepB) : b;
    final numA = int.tryParse(headA.trim());
    final numB = int.tryParse(headB.trim());
    if (numA != null && numB != null && numA != numB) {
      return numA.compareTo(numB);
    }
    return a.compareTo(b);
  }

  _LegacyCutoff? _cutoffFor(String legacyKey) {
    _LegacyCutoff? cutoff;
    void consider(int ms, String? version) {
      final next = _LegacyCutoff(ms, version);
      if (cutoff == null) {
        cutoff = next;
        return;
      }
      final a = cutoff!;
      int cmp;
      if (a.version != null &&
          a.version!.isNotEmpty &&
          version != null &&
          version.isNotEmpty) {
        cmp = _compareVersion(version, a.version!);
        if (cmp == 0) cmp = ms.compareTo(a.ms);
      } else {
        cmp = ms.compareTo(a.ms);
      }
      if (cmp > 0) cutoff = next;
    }

    if (clearAtMs != null &&
        (clearScopePrefix.isEmpty || legacyKey.startsWith(clearScopePrefix))) {
      consider(clearAtMs!, clearVersion);
    }
    for (final tombstone in tombstones) {
      if (tombstone.legacyKey != legacyKey) continue;
      consider(tombstone.deletedAtMs, tombstone.version);
    }
    return cutoff;
  }

  /// 记录相对删除/清空边界的分类：live / deleted / ambiguous。
  int _classify(LegacyMigrationRecord record, _LegacyCutoff? cutoff) {
    if (cutoff == null) return 0;
    final recVersion = record.version;
    if (recVersion != null &&
        recVersion.isNotEmpty &&
        cutoff.version != null &&
        cutoff.version!.isNotEmpty) {
      final cmp = _compareVersion(recVersion, cutoff.version!);
      if (cmp < 0) return -1;
      if (cmp == 0) return 1;
      return 0;
    }
    if (record.updatedAtMs < cutoff.ms) return -1;
    if (record.updatedAtMs == cutoff.ms) return 1;
    return 0;
  }

  /// 旧端可读的 live 记录：
  /// - 早于删除/清空版本 → 已删；
  /// - 等于删除/清空版本 → 证据不足，隔离待确认（不进入 live）；
  /// - 晚于删除/清空版本 → 删除/清空后重新观看，保留（replay）。
  List<LegacyMigrationRecord> get liveRecords {
    final result = <LegacyMigrationRecord>[];
    for (final record in records) {
      if (_classify(record, _cutoffFor(record.legacyKey)) == 0) {
        result.add(record);
      }
    }
    result.sort(_compareRecordOrder);
    return result;
  }

  /// 删除/清空版本与记录版本相同：证据不足，隔离待确认。
  List<LegacyMigrationRecord> get quarantinedRecords {
    final result = <LegacyMigrationRecord>[];
    for (final record in records) {
      if (_classify(record, _cutoffFor(record.legacyKey)) == 1) {
        result.add(record);
      }
    }
    result.sort(_compareRecordOrder);
    return result;
  }
}

class _LegacyCutoff {
  const _LegacyCutoff(this.ms, this.version);

  final int ms;
  final String? version;
}

class MigratedRecord {
  const MigratedRecord({
    required this.eventKey,
    required this.legacyKey,
    required this.name,
    required this.updatedAtMs,
    required this.positionMs,
    required this.durationMs,
    this.version,
    this.order = 0,
    this.payload,
  });

  final String eventKey;
  final String legacyKey;
  final String name;
  final int updatedAtMs;
  final int positionMs;
  final int durationMs;
  final String? version;
  final int order;
  final Map<String, dynamic>? payload;

  Map<String, dynamic> toJson() => {
    'eventKey': eventKey,
    'legacyKey': legacyKey,
    'name': name,
    'updatedAtMs': updatedAtMs,
    'positionMs': positionMs,
    'durationMs': durationMs,
    if (version != null && version!.isNotEmpty) 'version': version,
    if (order != 0) 'order': order,
    if (payload != null) 'payload': payload,
  };

  static MigratedRecord? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final eventKey = map['eventKey'];
    final legacyKey = map['legacyKey'];
    final name = map['name'];
    final updatedAtMs = map['updatedAtMs'];
    final positionMs = map['positionMs'];
    final durationMs = map['durationMs'];
    final version = map['version'];
    final order = map['order'];
    final payload = map['payload'];
    if (eventKey is! String || eventKey.isEmpty) return null;
    if (legacyKey is! String || legacyKey.isEmpty) return null;
    if (name is! String) return null;
    if (updatedAtMs is! int || positionMs is! int || durationMs is! int) {
      return null;
    }
    if (version != null && version is! String) return null;
    if (order != null && order is! int) return null;
    if (payload != null && payload is! Map) return null;
    return MigratedRecord(
      eventKey: eventKey,
      legacyKey: legacyKey,
      name: name,
      updatedAtMs: updatedAtMs,
      positionMs: positionMs,
      durationMs: durationMs,
      version: version is String ? version : null,
      order: order is int ? order : 0,
      payload: payload is Map ? Map<String, dynamic>.from(payload) : null,
    );
  }
}

class MigratedTombstone {
  const MigratedTombstone({
    required this.legacyKey,
    required this.deletedAtMs,
    this.version,
    this.order = 0,
  });

  final String legacyKey;
  final int deletedAtMs;
  final String? version;
  final int order;

  Map<String, dynamic> toJson() => {
    'legacyKey': legacyKey,
    'deletedAtMs': deletedAtMs,
    if (version != null && version!.isNotEmpty) 'version': version,
    if (order != 0) 'order': order,
  };

  static MigratedTombstone? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final legacyKey = map['legacyKey'];
    final deletedAtMs = map['deletedAtMs'];
    final version = map['version'];
    final order = map['order'];
    if (legacyKey is! String || legacyKey.isEmpty || deletedAtMs is! int) {
      return null;
    }
    if (version != null && version is! String) return null;
    if (order != null && order is! int) return null;
    return MigratedTombstone(
      legacyKey: legacyKey,
      deletedAtMs: deletedAtMs,
      version: version is String ? version : null,
      order: order is int ? order : 0,
    );
  }
}

String canonicalJson(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((e) => e.toString()).toList()..sort();
    final buffer = StringBuffer('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) buffer.write(',');
      final key = keys[i];
      buffer.write(jsonEncode(key));
      buffer.write(':');
      buffer.write(canonicalJson(value[key]));
    }
    buffer.write('}');
    return buffer.toString();
  }
  if (value is List) {
    return '[${value.map(canonicalJson).join(',')}]';
  }
  return jsonEncode(value);
}

enum MigrationReadStatus { ok, absent, error }

class MigrationReadResult {
  const MigrationReadResult(this.status, this.content);

  final MigrationReadStatus status;
  final String? content;
}

/// 迁移存储接口：内存替身与真实文件存储共用同一套逻辑。
abstract class MigrationStore {
  String? read(String path);

  /// 区分缺失、正常读取与读取失败（权限/IO 错误不能伪装成缺失）。
  MigrationReadResult readResult(String path) {
    final content = read(path);
    if (content == null) {
      return const MigrationReadResult(MigrationReadStatus.absent, null);
    }
    return MigrationReadResult(MigrationReadStatus.ok, content);
  }

  /// 返回 false 表示写入失败（空间不足/权限/注入故障）。
  bool putRaw(String path, String content);

  bool remove(String path);

  Iterable<String> keys();
}

/// 内存文件替身：entries 模拟候选代/恢复副本/生效指针的落盘内容。
class InMemoryMigrationStore implements MigrationStore {
  final Map<String, String> entries = {};

  /// 可注入写失败（与真实 I/O 故障分开报告）。
  bool Function(String path)? failWrite;
  bool truncateOnFail = false;

  /// 可注入读取失败（与文件缺失/内容损坏区分）。
  final Set<String> failReadPaths = {};

  @override
  String? read(String path) => entries[path];

  @override
  MigrationReadResult readResult(String path) {
    if (failReadPaths.contains(path)) {
      return const MigrationReadResult(MigrationReadStatus.error, null);
    }
    final content = entries[path];
    if (content == null) {
      return const MigrationReadResult(MigrationReadStatus.absent, null);
    }
    return MigrationReadResult(MigrationReadStatus.ok, content);
  }

  @override
  bool putRaw(String path, String content) {
    if (failWrite != null && failWrite!(path)) {
      if (truncateOnFail) {
        entries[path] = content.substring(0, content.length ~/ 2);
      }
      return false;
    }
    entries[path] = content;
    return true;
  }

  @override
  bool remove(String path) {
    entries.remove(path);
    return true;
  }

  @override
  Iterable<String> keys() => entries.keys;
}

/// 真实文件存储：临时目录 + 真实文件（flush 落盘），复用同一路径格式。
///
/// 说明：指针使用「临时文件 + 重命名替换」尽量原子，但不宣称达到物理断电级
/// 事务语义；写入失败可通过 [failWrite] 注入并与内存故障分开报告。
class FileMigrationStore implements MigrationStore {
  FileMigrationStore(
    this.root, {
    this.failWrite,
    this.truncateOnFail = false,
    this.failRead,
  });

  final Directory root;
  bool Function(String path)? failWrite;
  bool truncateOnFail;

  /// 可注入读取失败（区分文件缺失/内容损坏与 IO 读取错误）。
  bool Function(String path)? failRead;

  File _file(String path) {
    final parts = path.split('/').where((e) => e.isNotEmpty).toList();
    return File([root.path, ...parts].join(Platform.pathSeparator));
  }

  @override
  String? read(String path) => readResult(path).content;

  @override
  MigrationReadResult readResult(String path) {
    if (failRead != null && failRead!(path)) {
      return const MigrationReadResult(MigrationReadStatus.error, null);
    }
    final file = _file(path);
    try {
      if (!file.existsSync()) {
        return const MigrationReadResult(MigrationReadStatus.absent, null);
      }
      return MigrationReadResult(
        MigrationReadStatus.ok,
        file.readAsStringSync(),
      );
    } catch (_) {
      return const MigrationReadResult(MigrationReadStatus.error, null);
    }
  }

  @override
  bool putRaw(String path, String content) {
    if (failWrite != null && failWrite!(path)) {
      if (truncateOnFail) {
        try {
          final file = _file(path);
          file.parent.createSync(recursive: true);
          file.writeAsStringSync(
            content.substring(0, content.length ~/ 2),
            flush: true,
          );
        } catch (_) {
          // 模拟部分写入失败
        }
      }
      return false;
    }
    try {
      final file = _file(path);
      file.parent.createSync(recursive: true);
      if (path == MigrationDrill.pointerPath) {
        // 指针：临时文件 flush 后，先把旧目标改名成备份，再改名替换；
        // 任何一步失败都不退回直接覆盖写，避免截断最后可用指针。
        final tmp = File('${file.path}.tmp');
        final bak = File('${file.path}.bak');
        tmp.writeAsStringSync(content, flush: true);
        if (bak.existsSync()) bak.deleteSync();
        final hadTarget = file.existsSync();
        if (hadTarget) file.renameSync(bak.path);
        try {
          tmp.renameSync(file.path);
        } catch (_) {
          if (hadTarget && bak.existsSync() && !file.existsSync()) {
            bak.renameSync(file.path);
          }
          if (tmp.existsSync()) tmp.deleteSync();
          return false;
        }
        if (bak.existsSync()) bak.deleteSync();
        return true;
      }
      file.writeAsStringSync(content, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  bool remove(String path) {
    try {
      final file = _file(path);
      if (file.existsSync()) file.deleteSync();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Iterable<String> keys() sync* {
    if (!root.existsSync()) return;
    for (final entity in root.listSync(recursive: true)) {
      if (entity is! File) continue;
      var rel = entity.path.substring(root.path.length);
      if (rel.startsWith(Platform.pathSeparator)) {
        rel = rel.substring(1);
      }
      if (rel.contains('.tmp')) continue;
      yield rel.replaceAll(Platform.pathSeparator, '/');
    }
  }
}

enum TrustedReadSource { none, legacy, generation, recoveryCopy, recoveryMode }

class TrustedReadResult {
  const TrustedReadResult({
    required this.source,
    required this.generation,
    required this.data,
    required this.reason,
    required this.readOnly,
    required this.memberWritesPaused,
    required this.canRetry,
    this.records = const [],
    this.tombstones = const [],
    this.quarantinedRecords = const [],
    this.sourceDigest,
  });

  final TrustedReadSource source;
  final int? generation;
  final Map<String, dynamic>? data;
  final String? reason;
  final bool readOnly;
  final bool memberWritesPaused;
  final bool canRetry;
  final List<MigratedRecord> records;
  final List<MigratedTombstone> tombstones;

  /// 证据不足（删除/清空时间与记录更新时间相同）被隔离待确认的旧记录。
  final List<LegacyMigrationRecord> quarantinedRecords;
  final String? sourceDigest;
}

class MigrationDrillResult {
  const MigrationDrillResult({
    required this.success,
    required this.alreadyMigrated,
    required this.failurePoint,
    required this.failureReason,
    required this.memberWritesPaused,
    required this.switched,
    required this.activeGenerationBefore,
    required this.activeGenerationAfter,
    required this.recordCount,
    required this.tombstoneCount,
    required this.createdRecords,
    required this.candidateBytes,
    required this.elapsedMicros,
    required this.sourceDigest,
    required this.eventKeys,
    this.quarantinedCount = 0,
    this.sourceChangedIgnored = false,
    this.recoveredFromRecoveryCopy = false,
  });

  final bool success;
  final bool alreadyMigrated;
  final MigrationFailurePoint failurePoint;
  final String? failureReason;
  final bool memberWritesPaused;
  final bool switched;
  final int? activeGenerationBefore;
  final int? activeGenerationAfter;
  final int recordCount;
  final int tombstoneCount;
  final int createdRecords;
  final int candidateBytes;
  final int elapsedMicros;
  final String sourceDigest;
  final List<String> eventKeys;

  /// 证据不足被隔离待确认的旧记录数。
  final int quarantinedCount;

  /// 已存在有效新数据时，旧源摘要变化被忽略（不覆盖新数据）。
  final bool sourceChangedIgnored;

  /// 主文件损坏但同代恢复副本有效，本次仅验证/读取恢复副本。
  final bool recoveredFromRecoveryCopy;
}

class MigrationDrill {
  MigrationDrill(this.store, {this.viewerId = ViewerId.defaultMember});

  final MigrationStore store;
  final ViewerId viewerId;

  static const String legacyPath = 'legacy/viewer-data.json';
  static const String pointerPath = 'viewer-data/active.json';

  /// 切换完成后写入的提交证据：指针被删/篡改时用于识别「已切换后损坏」，
  /// 防止静默回读旧键或自动启用未提交候选。
  static const String commitMarkerPath = 'viewer-data/committed.json';

  /// 提交意图：在切换指针前写入；用于识别「指针已写但提交标记失败/指针丢失」。
  static const String commitIntentPath = 'viewer-data/commit.intent.json';

  static String generationPath(int generation) =>
      'viewer-data/gen-$generation.json';
  static String recoveryPath(int generation) =>
      'viewer-data/gen-$generation.recovery.json';

  static final RegExp _generationPattern = RegExp(
    r'^viewer-data/gen-(\d+)\.json$',
  );

  int _nextGeneration() {
    var maxGeneration = 0;
    for (final key in store.keys()) {
      final match = _generationPattern.firstMatch(key);
      if (match != null) {
        final value = int.tryParse(match.group(1)!) ?? 0;
        if (value > maxGeneration) maxGeneration = value;
      }
    }
    final pointer = _readPointer();
    if (pointer != null && pointer.generation > maxGeneration) {
      maxGeneration = pointer.generation;
    }
    return maxGeneration + 1;
  }

  _PointerState _readPointerState() {
    final result = store.readResult(pointerPath);
    if (result.status == MigrationReadStatus.absent) {
      return const _PointerState(_PointerStatus.absent, null);
    }
    if (result.status == MigrationReadStatus.error) {
      return const _PointerState(_PointerStatus.readError, null);
    }
    final raw = result.content;
    if (raw == null || raw.trim().isEmpty) {
      return const _PointerState(_PointerStatus.corrupted, null);
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const _PointerState(_PointerStatus.corrupted, null);
      }
      final map = Map<String, dynamic>.from(decoded);
      final generation = map['generation'];
      final viewer = map['viewerId'];
      final digest = map['digest'];
      final sourceDigest = map['sourceDigest'];
      final bytes = map['bytes'];
      if (generation is! int || generation < 1) {
        return const _PointerState(_PointerStatus.corrupted, null);
      }
      if (viewer is! String || viewer.isEmpty) {
        return const _PointerState(_PointerStatus.corrupted, null);
      }
      if (digest is! String || digest.isEmpty) {
        return const _PointerState(_PointerStatus.corrupted, null);
      }
      if (sourceDigest is! String || sourceDigest.isEmpty) {
        return const _PointerState(_PointerStatus.corrupted, null);
      }
      if (bytes is! int) {
        return const _PointerState(_PointerStatus.corrupted, null);
      }
      return _PointerState(
        _PointerStatus.valid,
        _Pointer(
          generation: generation,
          viewerId: viewer,
          digest: digest,
          sourceDigest: sourceDigest,
          bytes: bytes,
        ),
      );
    } catch (_) {
      return const _PointerState(_PointerStatus.corrupted, null);
    }
  }

  _Pointer? _readPointer() {
    final state = _readPointerState();
    return state.status == _PointerStatus.valid ? state.pointer : null;
  }

  _CommitMarker? _parseCommitEvidence(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final generation = map['generation'];
      final viewer = map['viewerId'];
      final digest = map['digest'];
      final sourceDigest = map['sourceDigest'];
      if (generation is! int || generation < 1) return null;
      if (viewer is! String || viewer.isEmpty) return null;
      if (digest is! String || digest.isEmpty) return null;
      if (sourceDigest is! String || sourceDigest.isEmpty) return null;
      return _CommitMarker(
        generation: generation,
        viewerId: viewer,
        digest: digest,
        sourceDigest: sourceDigest,
      );
    } catch (_) {
      return null;
    }
  }

  _CommitMarker? _readCommitMarker() =>
      _parseCommitEvidence(store.readResult(commitMarkerPath).content);

  _CommitMarker? _readCommitIntent() =>
      _parseCommitEvidence(store.readResult(commitIntentPath).content);

  bool _evidenceReadFailed() {
    return store.readResult(commitMarkerPath).status ==
            MigrationReadStatus.error ||
        store.readResult(commitIntentPath).status == MigrationReadStatus.error;
  }

  /// 区分缺失/读取失败/内容损坏地读取候选代。
  _StoredCheck _checkStoredAtGeneration(int generation, _Pointer pointer) {
    final result = store.readResult(generationPath(generation));
    if (result.status == MigrationReadStatus.error) {
      return const _StoredCheck('readError', null);
    }
    if (result.status == MigrationReadStatus.absent) {
      return const _StoredCheck('missingCandidate', null);
    }
    return _checkStoredCandidate(result.content, pointer);
  }

  _StoredCheck _checkRecoveryAtGeneration(int generation, _Pointer pointer) {
    final result = store.readResult(recoveryPath(generation));
    if (result.status == MigrationReadStatus.error) {
      return const _StoredCheck('readError', null);
    }
    if (result.status == MigrationReadStatus.absent) {
      return const _StoredCheck('missingRecovery', null);
    }
    return _checkStoredCandidate(result.content, pointer);
  }

  bool _hasCandidateGenerationFiles() {
    for (final key in store.keys()) {
      if (_generationPattern.hasMatch(key)) return true;
      if (key.startsWith('viewer-data/gen-') && key.endsWith('.json')) {
        return true;
      }
    }
    return false;
  }

  String _eventKey(String sourceDigest, String legacyKey) => sha256
      .convert(utf8.encode('$sourceDigest|${viewerId.value}|$legacyKey'))
      .toString();

  Map<String, dynamic> _buildCandidate(
    LegacySourceData legacy,
    String sourceDigest,
    int generation,
  ) {
    final live = legacy.liveRecords.toList();
    final tombstones = legacy.tombstones.toList()
      ..sort((a, b) {
        if (a.order != b.order) return a.order.compareTo(b.order);
        return a.legacyKey.compareTo(b.legacyKey);
      });
    final records = live.map((record) {
      return MigratedRecord(
        eventKey: _eventKey(sourceDigest, record.legacyKey),
        legacyKey: record.legacyKey,
        name: record.name,
        updatedAtMs: record.updatedAtMs,
        positionMs: record.positionMs,
        durationMs: record.durationMs,
        version: record.version,
        order: record.order,
        payload: record.payload,
      ).toJson();
    }).toList();
    final quarantinedKeys = legacy.quarantinedRecords
        .map((e) => e.legacyKey)
        .toSet();
    assert(
      !records.any((e) => quarantinedKeys.contains((e as Map)['legacyKey'])),
    );
    final quarantined =
        legacy.quarantinedRecords.map((record) {
          return {
            'legacyKey': record.legacyKey,
            'name': record.name,
            'updatedAtMs': record.updatedAtMs,
            'positionMs': record.positionMs,
            'durationMs': record.durationMs,
            'reason': 'deleteBoundaryAmbiguous',
          };
        }).toList()..sort(
          (a, b) =>
              (a['legacyKey'] as String).compareTo(b['legacyKey'] as String),
        );
    return {
      'schema': kViewerDataSchema,
      'generation': generation,
      'viewerId': viewerId.value,
      'sourceVersion': legacy.sourceVersion,
      'sourceDigest': sourceDigest,
      'records': records,
      'tombstones': tombstones.map((e) => e.toJson()).toList(),
      'counts': {'records': records.length, 'tombstones': tombstones.length},
      if (quarantined.isNotEmpty) 'quarantined': quarantined,
    };
  }

  /// 结构校验 + 与旧数据逐项对账；返回 null 表示通过。
  String? _verifyCandidate(
    Map<String, dynamic> data, {
    LegacySourceData? legacy,
    String? expectedSourceDigest,
    int? expectedGeneration,
  }) {
    for (final key in data.keys) {
      if (!kViewerDataCandidateKeys.contains(key)) {
        return 'unexpectedTopLevelKey:$key';
      }
    }
    if (data['schema'] != kViewerDataSchema) return 'badSchema';
    final generation = data['generation'];
    final sourceVersion = data['sourceVersion'];
    final sourceDigest = data['sourceDigest'];
    if (generation is! int) return 'badGeneration';
    if (sourceVersion is! int) return 'badSourceVersion';
    if (sourceDigest is! String || sourceDigest.isEmpty) {
      return 'badSourceDigest';
    }
    if (data['viewerId'] != viewerId.value) return 'badViewerId';
    if (expectedGeneration != null && generation != expectedGeneration) {
      return 'generationMismatch';
    }
    if (expectedSourceDigest != null && sourceDigest != expectedSourceDigest) {
      return 'sourceDigestMismatch';
    }
    final rawRecords = data['records'];
    final rawTombstones = data['tombstones'];
    final counts = data['counts'];
    if (rawRecords is! List || rawTombstones is! List || counts is! Map) {
      return 'badLists';
    }
    if (counts['records'] != rawRecords.length ||
        counts['tombstones'] != rawTombstones.length) {
      return 'countMismatch';
    }
    final tombstones = <MigratedTombstone>[];
    final tombstoneKeys = <String>{};
    for (final raw in rawTombstones) {
      final tombstone = MigratedTombstone.tryFromJson(raw);
      if (tombstone == null) return 'badTombstone';
      if (!tombstoneKeys.add(tombstone.legacyKey)) return 'duplicateTombstone';
      tombstones.add(tombstone);
    }
    final seenKeys = <String>{};
    final records = <MigratedRecord>[];
    for (final raw in rawRecords) {
      final record = MigratedRecord.tryFromJson(raw);
      if (record == null) return 'badRecord';
      if (!seenKeys.add(record.legacyKey)) return 'duplicateRecordKey';
      if (tombstoneKeys.contains(record.legacyKey)) {
        // 删除后重新观看由“记录版本晚于删除版本”决定；有 legacy 时由精确对账兜底。
        final tomb = tombstones.firstWhere(
          (t) => t.legacyKey == record.legacyKey,
        );
        bool deleted;
        final recVersion = record.version;
        final tombVersion = tomb.version;
        if (recVersion != null &&
            recVersion.isNotEmpty &&
            tombVersion != null &&
            tombVersion.isNotEmpty) {
          deleted =
              LegacySourceData._compareVersion(recVersion, tombVersion) < 0;
        } else {
          final clear = data['clearAtMs'];
          final cutoff = clear is int && clear > tomb.deletedAtMs
              ? clear
              : tomb.deletedAtMs;
          deleted = record.updatedAtMs <= cutoff;
        }
        if (deleted) return 'deletedRecordPresent';
      }
      if (record.eventKey != _eventKey(sourceDigest, record.legacyKey)) {
        return 'badEventKey';
      }
      records.add(record);
    }
    final rawQuarantined = data['quarantined'];
    if (rawQuarantined != null && rawQuarantined is! List) {
      return 'badQuarantined';
    }
    final quarantinedList = rawQuarantined is List ? rawQuarantined : const [];
    for (final raw in quarantinedList) {
      if (raw is! Map) return 'badQuarantined';
      final legacyKey = raw['legacyKey'];
      if (legacyKey is! String || legacyKey.isEmpty) return 'badQuarantined';
      if (raw['reason'] != 'deleteBoundaryAmbiguous') {
        return 'badQuarantinedReason';
      }
    }
    if (legacy != null) {
      final expectedLive = legacy.liveRecords.toList();
      if (records.length != expectedLive.length) return 'recordCountDiff';
      for (var i = 0; i < expectedLive.length; i++) {
        final expected = expectedLive[i];
        final actual = records[i];
        if (actual.legacyKey != expected.legacyKey ||
            actual.name != expected.name ||
            actual.updatedAtMs != expected.updatedAtMs ||
            actual.positionMs != expected.positionMs ||
            actual.durationMs != expected.durationMs ||
            actual.version != expected.version ||
            actual.order != expected.order ||
            canonicalJson(actual.payload) != canonicalJson(expected.payload)) {
          return 'recordFieldDiff:${expected.legacyKey}';
        }
      }
      final expectedQuarantined = legacy.quarantinedRecords.toList()
        ..sort((a, b) => a.legacyKey.compareTo(b.legacyKey));
      if (quarantinedList.length != expectedQuarantined.length) {
        return 'quarantineCountDiff';
      }
      for (var i = 0; i < expectedQuarantined.length; i++) {
        final expected = expectedQuarantined[i];
        final actual = Map<String, dynamic>.from(quarantinedList[i] as Map);
        if (actual['legacyKey'] != expected.legacyKey ||
            actual['updatedAtMs'] != expected.updatedAtMs ||
            actual['positionMs'] != expected.positionMs ||
            actual['durationMs'] != expected.durationMs) {
          return 'quarantineFieldDiff:${expected.legacyKey}';
        }
      }
      final expectedTombstones = legacy.tombstones.toList()
        ..sort((a, b) {
          if (a.order != b.order) return a.order.compareTo(b.order);
          return a.legacyKey.compareTo(b.legacyKey);
        });
      if (tombstones.length != expectedTombstones.length) {
        return 'tombstoneCountDiff';
      }
      for (var i = 0; i < expectedTombstones.length; i++) {
        final expected = expectedTombstones[i];
        final actual = tombstones[i];
        if (actual.legacyKey != expected.legacyKey ||
            actual.deletedAtMs != expected.deletedAtMs ||
            actual.version != expected.version ||
            actual.order != expected.order) {
          return 'tombstoneFieldDiff:${expected.legacyKey}';
        }
      }
    }
    if (legacy != null && sourceDigest != legacy.digest) {
      return 'legacyDigestMismatch';
    }
    return null;
  }

  List<MigratedRecord> _recordsOf(Map<String, dynamic> data) {
    final result = <MigratedRecord>[];
    final raw = data['records'];
    if (raw is List) {
      for (final item in raw) {
        final record = MigratedRecord.tryFromJson(item);
        if (record != null) result.add(record);
      }
    }
    return result;
  }

  List<MigratedTombstone> _tombstonesOf(Map<String, dynamic> data) {
    final result = <MigratedTombstone>[];
    final raw = data['tombstones'];
    if (raw is List) {
      for (final item in raw) {
        final tombstone = MigratedTombstone.tryFromJson(item);
        if (tombstone != null) result.add(tombstone);
      }
    }
    return result;
  }

  MigrationDrillResult _failure({
    required String reason,
    required MigrationFailurePoint point,
    required int? activeBefore,
    required int? activeAfter,
    required int bytes,
    required int elapsed,
    required String sourceDigest,
    bool memberWritesPaused = true,
    bool switched = false,
    int recordCount = 0,
    int tombstoneCount = 0,
    int createdRecords = 0,
    int quarantinedCount = 0,
    List<String> eventKeys = const [],
  }) => MigrationDrillResult(
    success: false,
    alreadyMigrated: false,
    failurePoint: point,
    failureReason: reason,
    memberWritesPaused: memberWritesPaused,
    switched: switched,
    activeGenerationBefore: activeBefore,
    activeGenerationAfter: activeAfter,
    recordCount: recordCount,
    tombstoneCount: tombstoneCount,
    createdRecords: createdRecords,
    candidateBytes: bytes,
    elapsedMicros: elapsed,
    sourceDigest: sourceDigest,
    eventKeys: eventKeys,
    quarantinedCount: quarantinedCount,
  );

  List<LegacyMigrationRecord> _quarantinedOf(Map<String, dynamic> data) {
    final result = <LegacyMigrationRecord>[];
    final raw = data['quarantined'];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final record = LegacyMigrationRecord.tryFromJson(item);
        if (record != null) result.add(record);
      }
    }
    return result;
  }

  int _quarantinedCountOf(Map<String, dynamic> data) {
    final raw = data['quarantined'];
    return raw is List ? raw.length : 0;
  }

  MigrationDrillResult run(
    LegacySourceData legacy, {
    MigrationFailurePoint failAt = MigrationFailurePoint.none,
  }) {
    final stopwatch = Stopwatch()..start();
    final existingLegacyRead = store.readResult(legacyPath);
    if (existingLegacyRead.status == MigrationReadStatus.absent) {
      store.putRaw(legacyPath, canonicalJson(legacy.toPersonalJson()));
    }
    final sourceDigest = legacy.digest;
    final liveRecords = legacy.liveRecords;
    final quarantinedCount = legacy.quarantinedRecords.length;
    final pointerState = _readPointerState();
    final pointerBefore = pointerState.pointer;
    final marker = _readCommitMarker();
    final intent = _readCommitIntent();
    final activeBefore = pointerBefore?.generation;

    int elapsed() {
      stopwatch.stop();
      return stopwatch.elapsedMicroseconds;
    }

    MigrationDrillResult fail(String reason, MigrationFailurePoint point) =>
        _failure(
          reason: reason,
          point: point,
          activeBefore: activeBefore,
          activeAfter: activeBefore,
          bytes: 0,
          elapsed: elapsed(),
          sourceDigest: sourceDigest,
          recordCount: liveRecords.length,
          tombstoneCount: legacy.tombstones.length,
          quarantinedCount: quarantinedCount,
        );

    if (_evidenceReadFailed()) {
      return fail('commitEvidenceReadError', MigrationFailurePoint.readError);
    }
    if (pointerState.status == _PointerStatus.readError) {
      return fail('pointerReadError', MigrationFailurePoint.readError);
    }
    // 提交证据（标记或意图）存在但指针缺失/损坏/被改：不重新覆盖或回读旧键。
    final evidence = marker ?? intent;
    if (evidence != null) {
      final pointerMatchesEvidence =
          pointerState.status == _PointerStatus.valid &&
          pointerBefore != null &&
          pointerBefore.generation == evidence.generation &&
          pointerBefore.digest == evidence.digest &&
          pointerBefore.viewerId == evidence.viewerId;
      if (!pointerMatchesEvidence) {
        return _failure(
          reason: pointerState.status == _PointerStatus.absent
              ? 'pointerMissingAfterCommit'
              : 'pointerDamagedAfterCommit',
          point: MigrationFailurePoint.pointerDamagedAfterCommit,
          activeBefore: evidence.generation,
          activeAfter: evidence.generation,
          bytes: 0,
          elapsed: elapsed(),
          sourceDigest: sourceDigest,
          memberWritesPaused: true,
          recordCount: 0,
          tombstoneCount: 0,
          createdRecords: 0,
          quarantinedCount: 0,
        );
      }
      // 意图已写、指针有效但提交标记缺失：提交未完成，保持恢复模式。
      if (marker == null) {
        return _failure(
          reason: 'commitIncomplete',
          point: MigrationFailurePoint.pointerDamagedAfterCommit,
          activeBefore: pointerBefore.generation,
          activeAfter: pointerBefore.generation,
          bytes: 0,
          elapsed: elapsed(),
          sourceDigest: sourceDigest,
          memberWritesPaused: true,
          recordCount: 0,
          tombstoneCount: 0,
          createdRecords: 0,
          quarantinedCount: 0,
        );
      }
    }
    if (marker != null && intent != null) {
      final intentMatches =
          intent.generation == marker.generation &&
          intent.digest == marker.digest &&
          intent.viewerId == marker.viewerId;
      if (!intentMatches) {
        return fail(
          'pointerTampered',
          MigrationFailurePoint.pointerDamagedAfterCommit,
        );
      }
    }
    if (pointerState.status == _PointerStatus.corrupted) {
      return fail(
        'pointerCorrupted',
        MigrationFailurePoint.pointerDamagedAfterCommit,
      );
    }

    // 已存在生效指针：先完整验真，再决定 alreadyMigrated / 忽略旧源变化 / 恢复模式。
    if (pointerBefore != null) {
      if (pointerBefore.viewerId != viewerId.value) {
        return fail(
          'pointerViewerMismatch',
          MigrationFailurePoint.pointerDamagedAfterCommit,
        );
      }
      MigrationDrillResult existingResult({
        required Map<String, dynamic> data,
        required bool viaRecovery,
      }) {
        final records = _recordsOf(data);
        final tombstones = _tombstonesOf(data);
        final sourceChanged = pointerBefore.sourceDigest != sourceDigest;
        stopwatch.stop();
        return MigrationDrillResult(
          success: true,
          alreadyMigrated: true,
          failurePoint: MigrationFailurePoint.none,
          failureReason: sourceChanged ? 'sourceDigestChangedIgnored' : null,
          memberWritesPaused: false,
          switched: false,
          activeGenerationBefore: pointerBefore.generation,
          activeGenerationAfter: pointerBefore.generation,
          recordCount: records.length,
          tombstoneCount: tombstones.length,
          createdRecords: 0,
          candidateBytes: utf8.encode(canonicalJson(data)).length,
          elapsedMicros: stopwatch.elapsedMicroseconds,
          sourceDigest: sourceDigest,
          eventKeys: records.map((e) => e.eventKey).toList(),
          quarantinedCount: _quarantinedCountOf(data),
          sourceChangedIgnored: sourceChanged,
          recoveredFromRecoveryCopy: viaRecovery,
        );
      }

      final activeCheck = _checkStoredAtGeneration(
        pointerBefore.generation,
        pointerBefore,
      );
      if (activeCheck.error == null && activeCheck.data != null) {
        return existingResult(data: activeCheck.data!, viaRecovery: false);
      }
      final recoveryCheck = _checkRecoveryAtGeneration(
        pointerBefore.generation,
        pointerBefore,
      );
      if (recoveryCheck.error == null && recoveryCheck.data != null) {
        return existingResult(data: recoveryCheck.data!, viaRecovery: true);
      }
      // 主文件与同代恢复副本均不可用/损坏：保持恢复模式、暂停写入，绝不报告成功或重新覆盖。
      final readFailure =
          activeCheck.error == 'readError' ||
          recoveryCheck.error == 'readError';
      stopwatch.stop();
      return MigrationDrillResult(
        success: false,
        alreadyMigrated: false,
        failurePoint: readFailure
            ? MigrationFailurePoint.readError
            : MigrationFailurePoint.activeAndRecoveryCorrupted,
        failureReason: readFailure
            ? 'activeOrRecoveryReadError'
            : 'activeAndRecoveryCopyCorrupted',
        memberWritesPaused: true,
        switched: false,
        activeGenerationBefore: activeBefore,
        activeGenerationAfter: activeBefore,
        recordCount: 0,
        tombstoneCount: 0,
        createdRecords: 0,
        candidateBytes: 0,
        elapsedMicros: stopwatch.elapsedMicroseconds,
        sourceDigest: sourceDigest,
        eventKeys: const [],
        quarantinedCount: 0,
      );
    }

    // 指针不存在且无提交证据：可能从未切换，也可能切换前中断（候选已写）。
    // 两种情况都只能保留旧数据只读，重试时写入新代，不启用未提交候选。
    final generation = _nextGeneration();
    final candidate = _buildCandidate(legacy, sourceDigest, generation);
    final candidateJson = canonicalJson(candidate);
    final bytes = utf8.encode(candidateJson).length;
    final liveCount = liveRecords.length;
    final tombstoneCount = legacy.tombstones.length;
    final eventKeys = _recordsOf(candidate).map((e) => e.eventKey).toList();

    MigrationDrillResult failCandidate(
      String reason,
      MigrationFailurePoint point,
    ) => _failure(
      reason: reason,
      point: point,
      activeBefore: activeBefore,
      activeAfter: activeBefore,
      bytes: bytes,
      elapsed: elapsed(),
      sourceDigest: sourceDigest,
      recordCount: liveCount,
      tombstoneCount: tombstoneCount,
      createdRecords: 0,
      eventKeys: const [],
      quarantinedCount: quarantinedCount,
    );

    if (failAt == MigrationFailurePoint.writeReturnedFalse) {
      return failCandidate('writeReturnedFalse', failAt);
    }
    if (failAt == MigrationFailurePoint.diskFull) {
      return failCandidate('diskFull', failAt);
    }
    if (failAt == MigrationFailurePoint.writeInterrupted) {
      final half = candidateJson.substring(0, candidateJson.length ~/ 2);
      store.putRaw(generationPath(generation), half);
      return failCandidate('writeInterrupted', failAt);
    }

    // 正常写候选代 + 同代恢复副本；任何真实写入失败都绝不切换指针。
    if (!store.putRaw(generationPath(generation), candidateJson)) {
      return failCandidate(
        'writeCandidateFailed:${generationPath(generation)}',
        MigrationFailurePoint.writeReturnedFalse,
      );
    }
    if (!store.putRaw(recoveryPath(generation), candidateJson)) {
      return failCandidate(
        'writeRecoveryCopyFailed:${recoveryPath(generation)}',
        MigrationFailurePoint.writeReturnedFalse,
      );
    }
    if (failAt == MigrationFailurePoint.verifyFailed) {
      final tampered = candidateJson.replaceFirst(
        kViewerDataSchema,
        '$kViewerDataSchema-tampered',
      );
      if (!store.putRaw(generationPath(generation), tampered)) {
        return failCandidate('tamperWriteFailed', failAt);
      }
    }

    // 校验读回内容与旧数据逐项对账；读取失败/缺失/损坏区分报告，失败绝不切换指针。
    final readback = store.readResult(generationPath(generation));
    String? verifyError;
    if (readback.status == MigrationReadStatus.error) {
      verifyError = 'readError';
    } else if (readback.status == MigrationReadStatus.absent ||
        readback.content == null) {
      verifyError = 'missingCandidate';
    } else {
      try {
        final decoded = jsonDecode(readback.content!);
        if (decoded is Map) {
          verifyError = _verifyCandidate(
            Map<String, dynamic>.from(decoded),
            legacy: legacy,
            expectedSourceDigest: sourceDigest,
            expectedGeneration: generation,
          );
        } else {
          verifyError = 'candidateNotMap';
        }
      } catch (error) {
        verifyError = 'parseError:$error';
      }
    }
    if (verifyError != null) {
      return failCandidate(
        'verifyFailed:$verifyError',
        verifyError == 'readError'
            ? MigrationFailurePoint.readError
            : MigrationFailurePoint.verifyFailed,
      );
    }
    if (failAt == MigrationFailurePoint.crashBeforePointerSwitch) {
      return failCandidate('crashBeforePointerSwitch', failAt);
    }

    // 最后一步：唯一生效指针 + 提交证据。
    final pointer = _Pointer(
      generation: generation,
      viewerId: viewerId.value,
      digest: sha256.convert(utf8.encode(candidateJson)).toString(),
      sourceDigest: sourceDigest,
      bytes: bytes,
    );
    final pointerJson = canonicalJson({
      'generation': pointer.generation,
      'viewerId': pointer.viewerId,
      'digest': pointer.digest,
      'sourceDigest': pointer.sourceDigest,
      'bytes': pointer.bytes,
    });
    final evidenceJson = canonicalJson({
      'generation': pointer.generation,
      'viewerId': pointer.viewerId,
      'digest': pointer.digest,
      'sourceDigest': pointer.sourceDigest,
    });
    // 两阶段提交证据：先写意图，再切换指针，最后写提交标记。
    if (!store.putRaw(commitIntentPath, evidenceJson)) {
      return failCandidate(
        'commitIntentWriteFailed',
        MigrationFailurePoint.writeReturnedFalse,
      );
    }
    if (!store.putRaw(pointerPath, pointerJson)) {
      store.remove(commitIntentPath);
      return failCandidate(
        'pointerWriteFailed',
        MigrationFailurePoint.writeReturnedFalse,
      );
    }
    if (!store.putRaw(commitMarkerPath, evidenceJson)) {
      // 指针已切换但提交标记失败：不得报告成功；保留意图让重启识别未完成提交。
      return failCandidate(
        'commitMarkerWriteFailed',
        MigrationFailurePoint.commitMarkerWriteFailed,
      );
    }
    store.remove(commitIntentPath);
    if (failAt == MigrationFailurePoint.crashAfterPointerSwitch) {
      return _failure(
        reason: 'crashAfterPointerSwitch',
        point: failAt,
        activeBefore: activeBefore,
        activeAfter: generation,
        bytes: bytes,
        elapsed: elapsed(),
        sourceDigest: sourceDigest,
        memberWritesPaused: false,
        switched: true,
        recordCount: liveCount,
        tombstoneCount: tombstoneCount,
        createdRecords: liveCount,
        eventKeys: eventKeys,
        quarantinedCount: quarantinedCount,
      );
    }
    stopwatch.stop();
    return MigrationDrillResult(
      success: true,
      alreadyMigrated: false,
      failurePoint: MigrationFailurePoint.none,
      failureReason: null,
      memberWritesPaused: false,
      switched: true,
      activeGenerationBefore: activeBefore,
      activeGenerationAfter: generation,
      recordCount: liveCount,
      tombstoneCount: tombstoneCount,
      createdRecords: liveCount,
      candidateBytes: bytes,
      elapsedMicros: stopwatch.elapsedMicroseconds,
      sourceDigest: sourceDigest,
      eventKeys: eventKeys,
      quarantinedCount: quarantinedCount,
    );
  }

  /// 旧数据只读解析（含删除/清空时间语义与隔离）。
  TrustedReadResult _readLegacyReadOnly({
    required String reason,
    required bool canRetry,
  }) {
    final legacyRead = store.readResult(legacyPath);
    if (legacyRead.status == MigrationReadStatus.error) {
      return const TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: null,
        data: null,
        reason: 'legacyReadError',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }
    final rawLegacy = legacyRead.content;
    if (legacyRead.status == MigrationReadStatus.absent || rawLegacy == null) {
      return const TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: null,
        data: null,
        reason: 'noLegacyAndNoPointer',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }
    try {
      final decoded = jsonDecode(rawLegacy);
      if (decoded is! Map) {
        return const TrustedReadResult(
          source: TrustedReadSource.recoveryMode,
          generation: null,
          data: null,
          reason: 'legacyCorrupted',
          readOnly: true,
          memberWritesPaused: true,
          canRetry: false,
        );
      }
      final map = Map<String, dynamic>.from(decoded);
      final parsedDigest = _digestOfLegacyStoredMap(map);
      final records = <LegacyMigrationRecord>[];
      final rawRecords = map['records'];
      if (rawRecords is List) {
        for (final item in rawRecords) {
          final legacyRecord = LegacyMigrationRecord.tryFromJson(item);
          if (legacyRecord == null) {
            return const TrustedReadResult(
              source: TrustedReadSource.recoveryMode,
              generation: null,
              data: null,
              reason: 'legacyRecordCorrupted',
              readOnly: true,
              memberWritesPaused: true,
              canRetry: false,
            );
          }
          records.add(legacyRecord);
        }
      }
      final tombstones = <LegacyTombstone>[];
      final rawTombstones = map['tombstones'];
      if (rawTombstones is List) {
        for (final item in rawTombstones) {
          final legacyTombstone = LegacyTombstone.tryFromJson(item);
          if (legacyTombstone == null) {
            return const TrustedReadResult(
              source: TrustedReadSource.recoveryMode,
              generation: null,
              data: null,
              reason: 'legacyTombstoneCorrupted',
              readOnly: true,
              memberWritesPaused: true,
              canRetry: false,
            );
          }
          tombstones.add(legacyTombstone);
        }
      }
      final sourceVersion = map['sourceVersion'];
      final clearAtMs = map['clearAtMs'];
      final clearScope = map['clearScopePrefix'];
      final clearVersion = map['clearVersion'];
      final source = LegacySourceData(
        sourceVersion: sourceVersion is int ? sourceVersion : 0,
        records: records,
        tombstones: tombstones,
        clearAtMs: clearAtMs is int ? clearAtMs : null,
        clearVersion: clearVersion is String ? clearVersion : null,
        clearScopePrefix: clearScope is String ? clearScope : '',
      );
      final live = source.liveRecords.toList();
      final migrated = live
          .map(
            (record) => MigratedRecord(
              eventKey: _eventKey(parsedDigest, record.legacyKey),
              legacyKey: record.legacyKey,
              name: record.name,
              updatedAtMs: record.updatedAtMs,
              positionMs: record.positionMs,
              durationMs: record.durationMs,
              version: record.version,
              order: record.order,
              payload: record.payload,
            ),
          )
          .toList();
      final tombstonesMigrated =
          tombstones
              .map(
                (t) => MigratedTombstone(
                  legacyKey: t.legacyKey,
                  deletedAtMs: t.deletedAtMs,
                  version: t.version,
                  order: t.order,
                ),
              )
              .toList()
            ..sort((a, b) {
              if (a.order != b.order) return a.order.compareTo(b.order);
              return a.legacyKey.compareTo(b.legacyKey);
            });
      final quarantined = source.quarantinedRecords.toList()
        ..sort((a, b) => a.legacyKey.compareTo(b.legacyKey));
      return TrustedReadResult(
        source: TrustedReadSource.legacy,
        generation: null,
        data: map,
        reason: reason,
        readOnly: true,
        memberWritesPaused: true,
        canRetry: canRetry,
        records: migrated,
        tombstones: tombstonesMigrated,
        quarantinedRecords: quarantined,
        sourceDigest: parsedDigest,
      );
    } catch (_) {
      return const TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: null,
        data: null,
        reason: 'legacyCorrupted',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }
  }

  /// 可信读取：要么只有一个可信读源，要么明确进入恢复模式。
  TrustedReadResult readTrusted() {
    final pointerState = _readPointerState();
    final marker = _readCommitMarker();
    final intent = _readCommitIntent();

    if (_evidenceReadFailed()) {
      return TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: marker?.generation ?? intent?.generation,
        data: null,
        reason: 'commitEvidenceReadError',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }
    if (pointerState.status == _PointerStatus.readError) {
      return TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: marker?.generation ?? intent?.generation,
        data: null,
        reason: 'pointerReadError',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }
    if (pointerState.status == _PointerStatus.corrupted) {
      final hasEvidence = marker != null || intent != null;
      return TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: marker?.generation ?? intent?.generation,
        data: null,
        reason: hasEvidence
            ? 'pointerCorruptedAfterCommit'
            : 'pointerCorrupted',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }

    if (pointerState.status == _PointerStatus.absent) {
      if (marker != null || intent != null) {
        // 已切换后指针被删除（或提交标记失败后指针丢失）：禁止静默回读旧键。
        return TrustedReadResult(
          source: TrustedReadSource.recoveryMode,
          generation: (marker ?? intent)!.generation,
          data: null,
          reason: 'pointerMissingAfterCommit',
          readOnly: true,
          memberWritesPaused: true,
          canRetry: false,
        );
      }
      final pendingCandidate = _hasCandidateGenerationFiles();
      return _readLegacyReadOnly(
        reason: pendingCandidate
            ? 'candidatePendingPointerNotSwitched'
            : 'notMigratedYet',
        canRetry: true,
      );
    }

    final pointer = pointerState.pointer!;
    if (marker != null &&
        (marker.generation != pointer.generation ||
            marker.digest != pointer.digest ||
            marker.viewerId != pointer.viewerId)) {
      // 指针被篡改：绝不静默回退旧数据或自动启用其它代。
      return TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: pointer.generation,
        data: null,
        reason: 'pointerTampered',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }
    if (marker == null && intent != null) {
      final intentMatches =
          intent.generation == pointer.generation &&
          intent.digest == pointer.digest &&
          intent.viewerId == pointer.viewerId;
      if (!intentMatches) {
        return TrustedReadResult(
          source: TrustedReadSource.recoveryMode,
          generation: pointer.generation,
          data: null,
          reason: 'pointerTampered',
          readOnly: true,
          memberWritesPaused: true,
          canRetry: false,
        );
      }
      // 指针有效但提交标记没写成：提交未完成，停在恢复模式。
      return TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: pointer.generation,
        data: null,
        reason: 'commitIncomplete',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }
    if (pointer.viewerId != viewerId.value) {
      return TrustedReadResult(
        source: TrustedReadSource.recoveryMode,
        generation: pointer.generation,
        data: null,
        reason: 'pointerViewerMismatch',
        readOnly: true,
        memberWritesPaused: true,
        canRetry: false,
      );
    }

    final activeCheck = _checkStoredAtGeneration(pointer.generation, pointer);
    if (activeCheck.error == null && activeCheck.data != null) {
      return TrustedReadResult(
        source: TrustedReadSource.generation,
        generation: pointer.generation,
        data: activeCheck.data,
        reason: null,
        readOnly: false,
        memberWritesPaused: false,
        canRetry: false,
        records: _recordsOf(activeCheck.data!),
        tombstones: _tombstonesOf(activeCheck.data!),
        quarantinedRecords: _quarantinedOf(activeCheck.data!),
        sourceDigest: pointer.sourceDigest,
      );
    }

    // 当前代损坏：优先同代有效恢复副本，禁止回读旧数据。
    final recoveryCheck = _checkRecoveryAtGeneration(
      pointer.generation,
      pointer,
    );
    if (recoveryCheck.error == null && recoveryCheck.data != null) {
      return TrustedReadResult(
        source: TrustedReadSource.recoveryCopy,
        generation: pointer.generation,
        data: recoveryCheck.data,
        reason: 'activeCorruptedUsingSameGenerationRecoveryCopy',
        readOnly: false,
        memberWritesPaused: false,
        canRetry: false,
        records: _recordsOf(recoveryCheck.data!),
        tombstones: _tombstonesOf(recoveryCheck.data!),
        quarantinedRecords: _quarantinedOf(recoveryCheck.data!),
        sourceDigest: pointer.sourceDigest,
      );
    }
    final hadReadError =
        activeCheck.error == 'readError' || recoveryCheck.error == 'readError';
    return TrustedReadResult(
      source: TrustedReadSource.recoveryMode,
      generation: pointer.generation,
      data: null,
      reason: hadReadError
          ? 'activeAndRecoveryReadError'
          : 'activeAndRecoveryCopyCorrupted',
      readOnly: true,
      memberWritesPaused: true,
      canRetry: false,
    );
  }

  _StoredCheck _checkStoredCandidate(String? raw, _Pointer pointer) {
    if (raw == null || raw.isEmpty) {
      return const _StoredCheck('missingContent', null);
    }
    final actualDigest = sha256.convert(utf8.encode(raw)).toString();
    if (actualDigest != pointer.digest) {
      return const _StoredCheck('digestMismatch', null);
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const _StoredCheck('notMap', null);
      final data = Map<String, dynamic>.from(decoded);
      final error = _verifyCandidate(
        data,
        expectedSourceDigest: pointer.sourceDigest,
        expectedGeneration: pointer.generation,
      );
      if (error != null) return _StoredCheck(error, null);
      return _StoredCheck(null, data);
    } catch (error) {
      return _StoredCheck('parseError:$error', null);
    }
  }
}

enum _PointerStatus { absent, valid, corrupted, readError }

class _PointerState {
  const _PointerState(this.status, this.pointer);

  final _PointerStatus status;
  final _Pointer? pointer;
}

class _CommitMarker {
  const _CommitMarker({
    required this.generation,
    required this.viewerId,
    required this.digest,
    required this.sourceDigest,
  });

  final int generation;
  final String viewerId;
  final String digest;
  final String sourceDigest;
}

class _Pointer {
  const _Pointer({
    required this.generation,
    required this.viewerId,
    required this.digest,
    required this.sourceDigest,
    required this.bytes,
  });

  final int generation;
  final String viewerId;
  final String digest;
  final String sourceDigest;
  final int bytes;
}

class _StoredCheck {
  const _StoredCheck(this.error, this.data);

  final String? error;
  final Map<String, dynamic>? data;
}

/// 由已存储的旧数据 map 重新计算摘要（用于旧数据只读校验）。
String _digestOfLegacyStoredMap(Map<String, dynamic> map) {
  final sourceVersion = map['sourceVersion'];
  if (sourceVersion is! int) return '';
  final records = <LegacyMigrationRecord>[];
  final rawRecords = map['records'];
  if (rawRecords is List) {
    for (final item in rawRecords) {
      final record = LegacyMigrationRecord.tryFromJson(item);
      if (record != null) records.add(record);
    }
  }
  final tombstones = <LegacyTombstone>[];
  final rawTombstones = map['tombstones'];
  if (rawTombstones is List) {
    for (final item in rawTombstones) {
      final tombstone = LegacyTombstone.tryFromJson(item);
      if (tombstone != null) tombstones.add(tombstone);
    }
  }
  return LegacySourceData(
    sourceVersion: sourceVersion,
    records: records,
    tombstones: tombstones,
    clearAtMs: map['clearAtMs'] is int ? map['clearAtMs'] as int : null,
    clearVersion: map['clearVersion'] is String
        ? map['clearVersion'] as String
        : null,
    clearScopePrefix: map['clearScopePrefix'] is String
        ? map['clearScopePrefix'] as String
        : '',
  ).digest;
}

/// 把 LocalStore 格式的合成快照适配为旧端迁移源数据（用于对账演练）。
///
/// 覆盖历史、收藏、搜索、片头片尾片段、字幕记忆与删除标记（含整库清空）；
/// 非白名单字段（如网盘凭据）只放入 [LegacySourceData.nonPersonal]，不会进候选。
class LocalStoreSnapshotAdapter {
  static const String historyCategory = 'history';
  static const String favoriteCategory = 'favorite';
  static const String searchCategory = 'search';
  static const String skipCategory = 'skip';
  static const String subtitleCategory = 'subtitle';

  static String _structuredKey(String category, List<Object?> parts) =>
      'ls:${jsonEncode([category, ...parts])}';

  static String historyLegacyKey(String key) =>
      _structuredKey(historyCategory, [key]);

  static String favoriteLegacyKey(String key) =>
      _structuredKey(favoriteCategory, [key]);

  static String searchLegacyKey(int index) =>
      _structuredKey(searchCategory, [index]);

  static String skipLegacyKey(String key) =>
      _structuredKey(skipCategory, [key]);

  static String subtitleLegacyKey(String resource, String episode) =>
      _structuredKey(subtitleCategory, [resource, episode]);

  static ({String category, List<Object?> parts})? _parseKey(String legacyKey) {
    if (!legacyKey.startsWith('ls:')) return null;
    try {
      final decoded = jsonDecode(legacyKey.substring(3));
      if (decoded is! List || decoded.isEmpty || decoded.first is! String) {
        return null;
      }
      return (category: decoded.first as String, parts: decoded.sublist(1));
    } catch (_) {
      return null;
    }
  }

  static String? categoryOfKey(String legacyKey) =>
      _parseKey(legacyKey)?.category;

  static int _timestampOfVersion(String? version) {
    if (version == null) return 0;
    final head = version.contains('|')
        ? version.substring(0, version.indexOf('|'))
        : version;
    return int.tryParse(head.trim()) ?? 0;
  }

  static LegacySourceData fromLocalStoreSnapshot(
    Map<String, dynamic> snapshot, {
    int sourceVersion = 1,
    Map<String, dynamic> nonPersonal = const {},
  }) {
    final records = <LegacyMigrationRecord>[];
    var order = 0;
    final history = snapshot['history'];
    if (history is List) {
      for (final item in history) {
        if (item is! Map) continue;
        final key = (item['key'] ?? '').toString();
        if (key.isEmpty) continue;
        records.add(
          LegacyMigrationRecord(
            legacyKey: historyLegacyKey(key),
            name: (item['name'] ?? 'history').toString(),
            updatedAtMs: (item['updatedAt'] as num?)?.toInt() ?? 0,
            positionMs: (item['positionMs'] as num?)?.toInt() ?? 0,
            durationMs: (item['durationMs'] as num?)?.toInt() ?? 0,
            version: item['syncVersion'] is String
                ? item['syncVersion'] as String
                : null,
            order: order++,
            payload: Map<String, dynamic>.from(item),
          ),
        );
      }
    }
    final favorites = snapshot['favorites'];
    if (favorites is List) {
      for (final item in favorites) {
        if (item is! Map) continue;
        final key = (item['key'] ?? '').toString();
        if (key.isEmpty) continue;
        records.add(
          LegacyMigrationRecord(
            legacyKey: favoriteLegacyKey(key),
            name: (item['name'] ?? 'favorite').toString(),
            updatedAtMs:
                (item['updatedAt'] as num?)?.toInt() ??
                (item['createdAt'] as num?)?.toInt() ??
                0,
            positionMs: 0,
            durationMs: 0,
            version: item['syncVersion'] is String
                ? item['syncVersion'] as String
                : null,
            order: order++,
            payload: Map<String, dynamic>.from(item),
          ),
        );
      }
    }
    final search = snapshot['searchHistory'];
    if (search is List) {
      for (var i = 0; i < search.length; i++) {
        records.add(
          LegacyMigrationRecord(
            legacyKey: searchLegacyKey(i),
            name: 'search',
            updatedAtMs: (snapshot['searchHistoryAt'] as num?)?.toInt() ?? 0,
            positionMs: 0,
            durationMs: 0,
            order: order++,
            payload: {'value': search[i].toString(), 'index': i},
          ),
        );
      }
    }
    final skips = snapshot['skipSegments'];
    if (skips is Map) {
      for (final entry in skips.entries) {
        final value = entry.value is Map
            ? Map<String, dynamic>.from(entry.value as Map)
            : const <String, dynamic>{};
        records.add(
          LegacyMigrationRecord(
            legacyKey: skipLegacyKey(entry.key.toString()),
            name: 'skip',
            updatedAtMs: (value['at'] as num?)?.toInt() ?? 0,
            positionMs: (value['intro'] as num?)?.toInt() ?? 0,
            durationMs: (value['outro'] as num?)?.toInt() ?? 0,
            order: order++,
            payload: value,
          ),
        );
      }
    }
    final subtitles = snapshot['subtitleChoices'];
    if (subtitles is Map) {
      for (final resource in subtitles.entries) {
        final choices = resource.value;
        if (choices is! Map) continue;
        for (final choice in choices.entries) {
          records.add(
            LegacyMigrationRecord(
              legacyKey: subtitleLegacyKey(
                resource.key.toString(),
                choice.key.toString(),
              ),
              name: choice.value.toString(),
              updatedAtMs: 0,
              positionMs: 0,
              durationMs: 0,
              order: order++,
              payload: {'choice': choice.value.toString()},
            ),
          );
        }
      }
    }
    final tombstones = <LegacyTombstone>[];
    String? clearVersion;
    int? clearAtMs;
    final rawTombstones = snapshot['historyTombstones'];
    if (rawTombstones is Map) {
      final deleted = rawTombstones['deleted'];
      if (deleted is Map) {
        var tombOrder = 0;
        for (final entry in deleted.entries) {
          final key = entry.key.toString();
          if (key.isEmpty) continue;
          final version = entry.value?.toString();
          tombstones.add(
            LegacyTombstone(
              legacyKey: historyLegacyKey(key),
              deletedAtMs: _timestampOfVersion(version),
              version: version,
              order: tombOrder++,
            ),
          );
        }
      }
      final clear = rawTombstones['clear'];
      if (clear is String && clear.trim().isNotEmpty) {
        clearVersion = clear;
        clearAtMs = _timestampOfVersion(clear);
      }
    }
    final privateData = <String, dynamic>{
      if (snapshot['driveAccounts'] != null)
        'driveAccounts': snapshot['driveAccounts'],
      ...nonPersonal,
    };
    return LegacySourceData(
      sourceVersion: sourceVersion,
      records: records,
      tombstones: tombstones,
      clearAtMs: clearAtMs,
      clearVersion: clearVersion,
      clearScopePrefix: clearAtMs == null ? '' : 'ls:["$historyCategory"',
      nonPersonal: privateData,
    );
  }

  /// 从已迁移数据还原 LocalStore 业务快照（保留完整业务字段与删除顺序）。
  static Map<String, dynamic> toLocalStoreSnapshot(Map<String, dynamic> data) {
    final result = <String, dynamic>{
      'history': <Map<String, dynamic>>[],
      'favorites': <Map<String, dynamic>>[],
      'searchHistory': <dynamic>[],
      'skipSegments': <String, dynamic>{},
      'subtitleChoices': <String, Map<String, dynamic>>{},
      'historyTombstones': <String, dynamic>{'deleted': <String, dynamic>{}},
    };
    final records = <MigratedRecord>[];
    final rawRecords = data['records'];
    if (rawRecords is List) {
      for (final item in rawRecords) {
        final record = MigratedRecord.tryFromJson(item);
        if (record != null) records.add(record);
      }
    }
    records.sort((a, b) {
      if (a.order != b.order) return a.order.compareTo(b.order);
      return a.legacyKey.compareTo(b.legacyKey);
    });
    final searchItems = <MapEntry<int, String>>[];
    for (final record in records) {
      final parsed = _parseKey(record.legacyKey);
      if (parsed == null) continue;
      final payload = record.payload ?? const <String, dynamic>{};
      switch (parsed.category) {
        case historyCategory:
          result['history'].add(Map<String, dynamic>.from(payload));
        case favoriteCategory:
          result['favorites'].add(Map<String, dynamic>.from(payload));
        case searchCategory:
          searchItems.add(
            MapEntry(
              (payload['index'] as num?)?.toInt() ?? 0,
              payload['value']?.toString() ?? '',
            ),
          );
        case skipCategory:
          if (parsed.parts.isNotEmpty) {
            result['skipSegments'][parsed.parts.first.toString()] =
                Map<String, dynamic>.from(payload);
          }
        case subtitleCategory:
          if (parsed.parts.length >= 2) {
            final resource = parsed.parts[0].toString();
            final episode = parsed.parts[1].toString();
            final map = result['subtitleChoices'].putIfAbsent(
              resource,
              () => <String, dynamic>{},
            );
            map[episode] = payload['choice']?.toString() ?? '';
          }
      }
    }
    searchItems.sort((a, b) => a.key.compareTo(b.key));
    result['searchHistory'] = searchItems.map((e) => e.value).toList();
    final tombstones = <MigratedTombstone>[];
    final rawTombstones = data['tombstones'];
    if (rawTombstones is List) {
      for (final item in rawTombstones) {
        final tomb = MigratedTombstone.tryFromJson(item);
        if (tomb != null) tombstones.add(tomb);
      }
    }
    tombstones.sort((a, b) {
      if (a.order != b.order) return a.order.compareTo(b.order);
      return a.legacyKey.compareTo(b.legacyKey);
    });
    final deleted = result['historyTombstones']['deleted'] as Map;
    for (final tomb in tombstones) {
      final parsed = _parseKey(tomb.legacyKey);
      if (parsed == null || parsed.parts.isEmpty) continue;
      final key = parsed.parts.first.toString();
      final version = tomb.version;
      deleted[key] =
          version ?? '${tomb.deletedAtMs.toString().padLeft(16, '0')}|legacy';
    }
    final clearVersion = data['clearVersion'];
    if (clearVersion is String && clearVersion.isNotEmpty) {
      result['historyTombstones']['clear'] = clearVersion;
    }
    return result;
  }
}
