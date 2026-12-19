/// 托管下载文件的安全删除守卫。
///
/// 清缓存、移除任务、删除明确选择的托管副本是三种不同操作：
/// - 清缓存只动流式缓存条目（见 stream_cache_io.dart）；
/// - 移除任务可以只清记录或按本守卫删除该任务自己的托管文件；
/// - 删除托管副本只删明确选择的、校验归属的离线副本。
///
/// 任何外部原片、越界路径、同名前缀目录、符号链接/目录联接、共享文件、
/// 正在播放的文件都不能成为删除目标。
library;

import 'package:path/path.dart' as p;

import '../../models/video_download.dart';
import '../../models/video_download_record.dart';
import 'download_file_ops.dart';

/// 删除前探测到的路径快照（测试可直接构造）。
class DownloadPathSnapshot {
  const DownloadPathSnapshot({
    required this.normalizedPath,
    required this.exists,
    this.isDirectory = false,
    this.isLink = false,
    this.realPath = '',
    this.size = 0,
    this.modifiedMs = 0,
  });

  final String normalizedPath;
  final bool exists;
  final bool isDirectory;
  final bool isLink;
  final String realPath;
  final int size;
  final int modifiedMs;
}

enum DownloadDeleteBlockReason {
  none,
  emptyPath,
  externalOriginal,
  notManagedCopy,
  unowned,
  outsideManagedRoot,
  notAFile,
  symlinkOrJunction,
  inUse,
  sharedReference,
  missing,
  protectedRetained,
  notCompleted,
  ambiguousTarget,
  notOwned,
  memberChanged,
  permissionDenied,
  fileChanged,
  taskStopFailed,
  protectedPath,
  recordMissing,
  other,
}

class DownloadDeleteDecision {
  const DownloadDeleteDecision({
    required this.allowed,
    required this.reason,
    required this.message,
    required this.normalizedPath,
  });

  final bool allowed;
  final DownloadDeleteBlockReason reason;
  final String message;
  final String normalizedPath;

  String get reasonWire => reason.name;
}

class DownloadDeleteOutcome {
  const DownloadDeleteOutcome({
    required this.allowed,
    required this.deleted,
    required this.reclaimedBytes,
    required this.reason,
    required this.message,
  });

  final bool allowed;
  final bool deleted;
  final int reclaimedBytes;
  final DownloadDeleteBlockReason reason;
  final String message;

  String get reasonWire => reason.name;
}

String _lowerIfWindows(String value) =>
    p.style == p.Style.windows ? value.toLowerCase() : value;

/// 规范化绝对路径（不解析链接）。
String normalizeDownloadPath(String path) =>
    p.normalize(p.absolute(path.trim()));

/// [target] 是否等于或位于 [root] 之内（拒绝同名前缀兄弟目录与 `..` 越界）。
bool isPathInsideRoot(String root, String target) {
  final r = _lowerIfWindows(normalizeDownloadPath(root));
  final t = _lowerIfWindows(normalizeDownloadPath(target));
  if (r.isEmpty || t.isEmpty) return false;
  if (r == t) return true;
  final sep = p.separator;
  final prefix = r.endsWith(sep) ? r : '$r$sep';
  return t.startsWith(prefix);
}

/// 纯函数：根据路径快照判断能否删除。
DownloadDeleteDecision evaluateDeleteDecision({
  required VideoDownloadRecord record,
  required List<VideoDownloadRecord> allRecords,
  required List<String> managedRoots,
  Set<String> inUsePaths = const <String>{},
  Set<String> sharedPaths = const <String>{},
  bool allowUnowned = false,
  bool allowRetained = false,
  DownloadPathSnapshot? snapshot,
  String Function(String path)? normalize,
}) {
  final norm = normalize ?? normalizeDownloadPath;
  final rawPath = record.filePath.trim();
  DownloadDeleteDecision block(
    DownloadDeleteBlockReason reason,
    String message, {
    String path = '',
  }) => DownloadDeleteDecision(
    allowed: false,
    reason: reason,
    message: message,
    normalizedPath: path,
  );
  if (record.resourceKind == DownloadResourceKind.externalOriginal) {
    return block(
      DownloadDeleteBlockReason.externalOriginal,
      '外部原片不属于下载缓存，不会被删除',
    );
  }
  if (record.resourceKind != DownloadResourceKind.offlineCopy &&
      record.resourceKind != DownloadResourceKind.legacyUnknown) {
    return block(
      DownloadDeleteBlockReason.notManagedCopy,
      '该资源不是托管离线副本，不能作为下载文件删除',
    );
  }
  if (record.ownership == DownloadOwnership.legacyUnowned && !allowUnowned) {
    return block(
      DownloadDeleteBlockReason.unowned,
      '旧任务没有成员归属，请先认领或由有权用户明确确认后再删除',
    );
  }
  if (record.retained && !allowRetained) {
    return block(
      DownloadDeleteBlockReason.protectedRetained,
      '该下载已设为保留，请先取消保留再清理',
    );
  }
  if (rawPath.isEmpty) {
    return block(DownloadDeleteBlockReason.emptyPath, '任务没有关联的本地文件');
  }
  final normalized = norm(rawPath);
  if (managedRoots.isEmpty) {
    return block(
      DownloadDeleteBlockReason.outsideManagedRoot,
      '没有可用的受控下载目录，拒绝删除',
      path: normalized,
    );
  }
  final inside = managedRoots.any((root) => isPathInsideRoot(root, normalized));
  if (!inside) {
    return block(
      DownloadDeleteBlockReason.outsideManagedRoot,
      '文件不在受控下载目录内，拒绝删除',
      path: normalized,
    );
  }
  final info = snapshot;
  if (info != null) {
    if (!info.exists) {
      return block(
        DownloadDeleteBlockReason.missing,
        '文件不存在，无需删除',
        path: normalized,
      );
    }
    if (info.isDirectory) {
      return block(
        DownloadDeleteBlockReason.notAFile,
        '目标是目录而不是下载文件，拒绝删除',
        path: normalized,
      );
    }
    if (info.isLink ||
        (info.realPath.isNotEmpty &&
            _lowerIfWindows(norm(info.realPath)) !=
                _lowerIfWindows(normalized))) {
      return block(
        DownloadDeleteBlockReason.symlinkOrJunction,
        '文件是符号链接或目录联接，拒绝删除',
        path: normalized,
      );
    }
    if (info.realPath.isNotEmpty &&
        !managedRoots.any(
          (root) => isPathInsideRoot(root, norm(info.realPath)),
        )) {
      return block(
        DownloadDeleteBlockReason.outsideManagedRoot,
        '链接指向受控下载目录之外，拒绝删除',
        path: normalized,
      );
    }
  }
  final lowerTarget = _lowerIfWindows(normalized);
  for (final used in inUsePaths) {
    if (_lowerIfWindows(norm(used)) == lowerTarget) {
      return block(
        DownloadDeleteBlockReason.inUse,
        '文件正在播放或被占用，暂不删除',
        path: normalized,
      );
    }
  }
  for (final shared in sharedPaths) {
    if (_lowerIfWindows(norm(shared)) == lowerTarget) {
      return block(
        DownloadDeleteBlockReason.sharedReference,
        '文件被其他任务或共享引用，不能单独删除',
        path: normalized,
      );
    }
  }
  for (final other in allRecords) {
    if (identical(other, record) || other.id == record.id) continue;
    final otherPath = other.filePath.trim();
    if (otherPath.isEmpty) continue;
    final otherNorm = _lowerIfWindows(norm(otherPath));
    if (otherNorm == lowerTarget) {
      return block(
        DownloadDeleteBlockReason.sharedReference,
        '文件被其他下载任务引用，不能单独删除',
        path: normalized,
      );
    }
  }
  return DownloadDeleteDecision(
    allowed: true,
    reason: DownloadDeleteBlockReason.none,
    message: '',
    normalizedPath: normalized,
  );
}

/// 纯函数：孤立文件（没有对应下载记录的文件）能否删除。
///
/// 与任务文件删除共用同一套边界规则：必须在受控下载目录内、不是目录/
/// 链接/目录联接、真实目标仍在根内；仍被任何记录（含未归属旧任务、
/// 外部原片、保留项、共享记录）引用的文件、正在播放/写入的文件、以及
/// 已清除记录留下的保护路径（tombstone）都不能作为孤立文件删除。
DownloadDeleteDecision evaluateOrphanDeleteDecision({
  required String path,
  required List<VideoDownloadRecord> allRecords,
  required List<String> managedRoots,
  Set<String> inUsePaths = const <String>{},
  Set<String> sharedPaths = const <String>{},
  Set<String> protectedPaths = const <String>{},
  DownloadPathSnapshot? snapshot,
  String Function(String path)? normalize,
}) {
  final norm = normalize ?? normalizeDownloadPath;
  DownloadDeleteDecision block(
    DownloadDeleteBlockReason reason,
    String message, {
    String target = '',
  }) => DownloadDeleteDecision(
    allowed: false,
    reason: reason,
    message: message,
    normalizedPath: target,
  );
  final rawPath = path.trim();
  if (rawPath.isEmpty) {
    return block(DownloadDeleteBlockReason.emptyPath, '文件路径为空');
  }
  final normalized = norm(rawPath);
  if (managedRoots.isEmpty) {
    return block(
      DownloadDeleteBlockReason.outsideManagedRoot,
      '没有可用的受控下载目录，拒绝删除',
      target: normalized,
    );
  }
  final inside = managedRoots.any((root) => isPathInsideRoot(root, normalized));
  if (!inside) {
    return block(
      DownloadDeleteBlockReason.outsideManagedRoot,
      '文件不在受控下载目录内，拒绝删除',
      target: normalized,
    );
  }
  final info = snapshot;
  if (info != null) {
    if (!info.exists) {
      return block(
        DownloadDeleteBlockReason.missing,
        '文件不存在，无需删除',
        target: normalized,
      );
    }
    if (info.isDirectory) {
      return block(
        DownloadDeleteBlockReason.notAFile,
        '目标是目录而不是下载文件，拒绝删除',
        target: normalized,
      );
    }
    if (info.isLink ||
        (info.realPath.isNotEmpty &&
            _lowerIfWindows(norm(info.realPath)) !=
                _lowerIfWindows(normalized))) {
      return block(
        DownloadDeleteBlockReason.symlinkOrJunction,
        '文件是符号链接或目录联接，拒绝删除',
        target: normalized,
      );
    }
    if (info.realPath.isNotEmpty &&
        !managedRoots.any(
          (root) => isPathInsideRoot(root, norm(info.realPath)),
        )) {
      return block(
        DownloadDeleteBlockReason.outsideManagedRoot,
        '链接指向受控下载目录之外，拒绝删除',
        target: normalized,
      );
    }
  }
  final lowerTarget = _lowerIfWindows(normalized);
  final baseTarget = lowerTarget.endsWith('.part')
      ? lowerTarget.substring(0, lowerTarget.length - 5)
      : lowerTarget;
  // 任何下载记录（包括其他成员、未归属旧任务、外部原片、保留项）引用
  // 同一路径或 `.part` 兄弟文件时都受保护。
  for (final record in allRecords) {
    final otherPath = record.filePath.trim();
    if (otherPath.isEmpty) continue;
    final otherLower = _lowerIfWindows(norm(otherPath));
    final otherBase = otherLower.endsWith('.part')
        ? otherLower.substring(0, otherLower.length - 5)
        : otherLower;
    final sameFile =
        otherLower == lowerTarget ||
        otherBase == baseTarget ||
        otherLower == '$lowerTarget.part' ||
        lowerTarget == '$otherLower.part';
    if (!sameFile) continue;
    if (record.resourceKind == DownloadResourceKind.externalOriginal) {
      return block(
        DownloadDeleteBlockReason.externalOriginal,
        '该路径属于外部原片，不属于下载缓存，拒绝删除',
        target: normalized,
      );
    }
    if (record.retained) {
      return block(
        DownloadDeleteBlockReason.protectedRetained,
        '该文件被保留任务引用，请先取消保留再清理',
        target: normalized,
      );
    }
    if (record.ownership == DownloadOwnership.legacyUnowned) {
      return block(
        DownloadDeleteBlockReason.unowned,
        '该文件属于未归属旧任务，不能作为孤立文件删除',
        target: normalized,
      );
    }
    return block(
      DownloadDeleteBlockReason.sharedReference,
      '文件仍被下载任务引用，不能作为孤立文件删除',
      target: normalized,
    );
  }
  // 已清除记录留下的保护信息：即使记录不在了，也不能把曾经登记过的
  // 文件（尤其是未知归属/原片路径）变成可随手删除的孤立文件。
  for (final protectedRaw in protectedPaths) {
    final protectedPath = protectedRaw.trim();
    if (protectedPath.isEmpty) continue;
    final protectedLower = _lowerIfWindows(norm(protectedPath));
    final protectedBase = protectedLower.endsWith('.part')
        ? protectedLower.substring(0, protectedLower.length - 5)
        : protectedLower;
    if (protectedLower == lowerTarget ||
        protectedBase == baseTarget ||
        protectedLower == '$lowerTarget.part' ||
        lowerTarget == '$protectedLower.part') {
      return block(
        DownloadDeleteBlockReason.protectedPath,
        '该路径曾登记为受保护文件（原片/旧任务/已清除记录），不会作为孤立文件删除',
        target: normalized,
      );
    }
  }
  for (final used in inUsePaths) {
    final usedLower = _lowerIfWindows(norm(used));
    final usedBase = usedLower.endsWith('.part')
        ? usedLower.substring(0, usedLower.length - 5)
        : usedLower;
    if (usedLower == lowerTarget ||
        usedLower == baseTarget ||
        usedBase == baseTarget) {
      return block(
        DownloadDeleteBlockReason.inUse,
        '文件正在播放或被占用，暂不删除',
        target: normalized,
      );
    }
  }
  for (final shared in sharedPaths) {
    final sharedLower = _lowerIfWindows(norm(shared));
    final sharedBase = sharedLower.endsWith('.part')
        ? sharedLower.substring(0, sharedLower.length - 5)
        : sharedLower;
    if (sharedLower == lowerTarget ||
        sharedBase == baseTarget ||
        sharedLower == baseTarget) {
      return block(
        DownloadDeleteBlockReason.sharedReference,
        '文件被其他任务或共享引用，不能删除',
        target: normalized,
      );
    }
  }
  return DownloadDeleteDecision(
    allowed: true,
    reason: DownloadDeleteBlockReason.none,
    message: '',
    normalizedPath: normalized,
  );
}

/// 带文件系统探测的守卫；管理器在删除任务文件/托管副本/孤立文件前调用。
class DownloadStorageGuard {
  DownloadStorageGuard({
    Future<DownloadFsInfo> Function(String path)? inspect,
    Future<bool> Function(String path)? deleteFile,
    List<String> Function()? managedRootsProvider,
    Set<String> Function()? inUsePathsProvider,
    Set<String> Function()? sharedPathsProvider,
    Set<String> Function()? protectedPathsProvider,
  }) : _inspect = inspect ?? inspectDownloadPath,
       _deleteFile = deleteFile ?? deleteFileIfExists,
       _managedRoots = managedRootsProvider ?? (() => const <String>[]),
       _inUsePaths = inUsePathsProvider ?? (() => const <String>{}),
       _sharedPaths = sharedPathsProvider ?? (() => const <String>{}),
       _protectedPaths = protectedPathsProvider ?? (() => const <String>{});

  final Future<DownloadFsInfo> Function(String path) _inspect;
  final Future<bool> Function(String path) _deleteFile;
  final List<String> Function() _managedRoots;
  final Set<String> Function() _inUsePaths;
  final Set<String> Function() _sharedPaths;
  final Set<String> Function() _protectedPaths;

  Future<DownloadPathSnapshot?> _snapshot(String path) async {
    final rawPath = path.trim();
    if (rawPath.isEmpty) return null;
    try {
      final info = await _inspect(rawPath);
      return DownloadPathSnapshot(
        normalizedPath: info.path,
        exists: info.exists,
        isDirectory: info.isDirectory,
        isLink: info.isLink,
        realPath: info.realPath,
        size: info.size,
        modifiedMs: info.modifiedMs,
      );
    } catch (_) {
      return null;
    }
  }

  Future<DownloadDeleteDecision> check({
    required VideoDownloadRecord record,
    required List<VideoDownloadRecord> allRecords,
    bool allowUnowned = false,
    bool allowRetained = false,
    List<String>? managedRootsOverride,
  }) async {
    final roots = managedRootsOverride ?? _managedRoots();
    final snapshot = await _snapshot(record.filePath);
    return evaluateDeleteDecision(
      record: record,
      allRecords: allRecords,
      managedRoots: roots,
      inUsePaths: _inUsePaths(),
      sharedPaths: _sharedPaths(),
      allowUnowned: allowUnowned,
      allowRetained: allowRetained,
      snapshot: snapshot,
    );
  }

  /// 仅当守卫通过时删除文件；返回实际回收字节数（删除前 stat 的大小）。
  Future<DownloadDeleteOutcome> deleteRecordFile({
    required VideoDownloadRecord record,
    required List<VideoDownloadRecord> allRecords,
    bool allowUnowned = false,
    bool allowRetained = false,
    List<String>? managedRootsOverride,
  }) async {
    final decision = await check(
      record: record,
      allRecords: allRecords,
      allowUnowned: allowUnowned,
      allowRetained: allowRetained,
      managedRootsOverride: managedRootsOverride,
    );
    if (!decision.allowed) {
      return DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: decision.reason,
        message: decision.message,
      );
    }
    // 删除前再次探测，防止检查与删除之间路径被换成链接/目录或文件被替换。
    DownloadFsInfo? before;
    try {
      before = await _inspect(decision.normalizedPath);
    } catch (_) {
      before = null;
    }
    if (before == null || !before.exists) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.missing,
        message: '文件不存在，无需删除',
      );
    }
    if (before.isDirectory) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.notAFile,
        message: '目标是目录而不是下载文件，拒绝删除',
      );
    }
    if (before.isLink ||
        (before.realPath.isNotEmpty &&
            _lowerIfWindows(normalizeDownloadPath(before.realPath)) !=
                _lowerIfWindows(decision.normalizedPath))) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.symlinkOrJunction,
        message: '文件是符号链接或目录联接，拒绝删除',
      );
    }
    final size = before.size;
    var deleted = false;
    try {
      deleted = await _deleteFile(decision.normalizedPath);
      // `.part` 也只在守卫通过后清理（它属于同一任务）；若 `.part` 是链接
      // 或目录，辅助函数本身只删链接/普通文件，不会递归删除目录目标。
      final partInfo = await _inspect('${decision.normalizedPath}.part');
      if (partInfo.exists &&
          !partInfo.isDirectory &&
          !partInfo.isLink &&
          (partInfo.realPath.isEmpty ||
              _lowerIfWindows(normalizeDownloadPath(partInfo.realPath)) ==
                  _lowerIfWindows(
                    normalizeDownloadPath('${decision.normalizedPath}.part'),
                  ))) {
        await _deleteFile('${decision.normalizedPath}.part');
      }
    } catch (_) {
      deleted = false;
    }
    return DownloadDeleteOutcome(
      allowed: true,
      deleted: deleted,
      reclaimedBytes: deleted ? size : 0,
      reason: DownloadDeleteBlockReason.none,
      message: deleted ? '' : '文件删除失败或已不存在',
    );
  }

  Future<DownloadDeleteDecision> checkOrphan({
    required String path,
    required List<VideoDownloadRecord> allRecords,
    List<String>? managedRootsOverride,
    Set<String>? protectedPathsOverride,
  }) async {
    final roots = managedRootsOverride ?? _managedRoots();
    final snapshot = await _snapshot(path);
    return evaluateOrphanDeleteDecision(
      path: path,
      allRecords: allRecords,
      managedRoots: roots,
      inUsePaths: _inUsePaths(),
      sharedPaths: _sharedPaths(),
      protectedPaths: protectedPathsOverride ?? _protectedPaths(),
      snapshot: snapshot,
    );
  }

  /// 删除孤立文件（未登记文件 / 遗留 `.part`）；只删这一个路径，不碰兄弟文件。
  Future<DownloadDeleteOutcome> deleteOrphanFile({
    required String path,
    required List<VideoDownloadRecord> allRecords,
    List<String>? managedRootsOverride,
    Set<String>? protectedPathsOverride,
  }) async {
    final decision = await checkOrphan(
      path: path,
      allRecords: allRecords,
      managedRootsOverride: managedRootsOverride,
      protectedPathsOverride: protectedPathsOverride,
    );
    if (!decision.allowed) {
      return DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: decision.reason,
        message: decision.message,
      );
    }
    DownloadFsInfo? before;
    try {
      before = await _inspect(decision.normalizedPath);
    } catch (_) {
      before = null;
    }
    if (before == null || !before.exists) {
      return const DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: DownloadDeleteBlockReason.missing,
        message: '文件不存在，无需删除',
      );
    }
    if (before.isDirectory ||
        before.isLink ||
        (before.realPath.isNotEmpty &&
            _lowerIfWindows(normalizeDownloadPath(before.realPath)) !=
                _lowerIfWindows(decision.normalizedPath))) {
      return DownloadDeleteOutcome(
        allowed: false,
        deleted: false,
        reclaimedBytes: 0,
        reason: before.isDirectory
            ? DownloadDeleteBlockReason.notAFile
            : DownloadDeleteBlockReason.symlinkOrJunction,
        message: '目标是目录或链接，拒绝删除',
      );
    }
    final size = before.size;
    var deleted = false;
    try {
      deleted = await _deleteFile(decision.normalizedPath);
    } catch (_) {
      deleted = false;
    }
    return DownloadDeleteOutcome(
      allowed: true,
      deleted: deleted,
      reclaimedBytes: deleted ? size : 0,
      reason: DownloadDeleteBlockReason.none,
      message: deleted ? '' : '文件删除失败或已不存在',
    );
  }
}
