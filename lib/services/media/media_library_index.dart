// 05C 选定目录媒体库：根目录感知的稳定身份、可取消的增量索引与手动纠错。
//
// 边界与规则：
// - 文件身份 = 根目录稳定 id + 规范相对路径；两个授权根下同相对路径的文件
//   是两个真实资源，绝不共用资源引用或版本 id；作品聚合仍按标题+年份；
// - 大小与修改时间只用于“疑似移动”的候选提示，历史与纠错迁移必须由用户确认；
// - 只有完整成功扫描（scanned / empty）才允许认定删除；离线、权限撤销、
//   部分失败、未授权、用户移除或取消都保留上一索引；
// - 纠错按资源引用精确作用，不会因为相对路径相同而作用到另一个根的文件；
// - 绝对路径只留在本索引供宿主解析资源，不进入播放请求、备份或日志；
// - 不跟随目录链接；越界相对路径直接拒绝；不移动、不改写原片。

import 'dart:async';

/// 单个扫描根的最终状态。只有 [scanned] 与 [empty] 表示完整成功。
enum MediaRootState {
  scanned,
  empty,
  unreachable,
  permissionRevoked,
  partialFailure,
  notAuthorized,
  userRemoved,
  canceled,
  unknown,
}

extension MediaRootStateX on MediaRootState {
  bool get isComplete =>
      this == MediaRootState.scanned || this == MediaRootState.empty;
  bool get isAvailable => isComplete;
  bool get isUnavailable =>
      this == MediaRootState.unreachable ||
      this == MediaRootState.permissionRevoked ||
      this == MediaRootState.notAuthorized ||
      this == MediaRootState.userRemoved;
}

class MediaRootStatus {
  const MediaRootStatus({
    required this.rootKey,
    this.label = '',
    required this.state,
    this.message = '',
    this.discovered = 0,
    this.scannedAtMs = 0,
  });

  final String rootKey;
  final String label;
  final MediaRootState state;
  final String message;
  final int discovered;
  final int scannedAtMs;

  MediaRootStatus copyWith({
    String? label,
    MediaRootState? state,
    String? message,
    int? discovered,
    int? scannedAtMs,
  }) => MediaRootStatus(
    rootKey: rootKey,
    label: label ?? this.label,
    state: state ?? this.state,
    message: message ?? this.message,
    discovered: discovered ?? this.discovered,
    scannedAtMs: scannedAtMs ?? this.scannedAtMs,
  );

  String get stateLabel {
    switch (state) {
      case MediaRootState.scanned:
        return '已扫描';
      case MediaRootState.empty:
        return '已扫描（空目录）';
      case MediaRootState.unreachable:
        return '目录不可达';
      case MediaRootState.permissionRevoked:
        return '权限已撤销';
      case MediaRootState.partialFailure:
        return '部分读取失败';
      case MediaRootState.notAuthorized:
        return '未授权';
      case MediaRootState.userRemoved:
        return '已移除';
      case MediaRootState.canceled:
        return '扫描已取消';
      case MediaRootState.unknown:
        return '状态未知';
    }
  }

  Map<String, dynamic> toJson() => {
    'rootKey': rootKey,
    'label': label,
    'state': state.name,
    'message': message,
    'discovered': discovered,
    'scannedAtMs': scannedAtMs,
  };

  static MediaRootStatus? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final rootKey = (map['rootKey'] ?? '').toString();
    if (rootKey.isEmpty) return null;
    MediaRootState state = MediaRootState.unknown;
    for (final value in MediaRootState.values) {
      if (value.name == map['state']) state = value;
    }
    return MediaRootStatus(
      rootKey: rootKey,
      label: (map['label'] ?? '').toString(),
      state: state,
      message: (map['message'] ?? '').toString(),
      discovered: (map['discovered'] as num?)?.toInt() ?? 0,
      scannedAtMs: (map['scannedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class MediaRootProbe {
  const MediaRootProbe(this.state, [this.message = '']);

  const MediaRootProbe.ok() : state = MediaRootState.scanned, message = '';

  final MediaRootState state;
  final String message;
}

/// 根目录在扫描期的失败。只允许表达根级状态，不携带绝对路径。
class MediaScanSourceException implements Exception {
  const MediaScanSourceException(this.state, this.message);

  final MediaRootState state;
  final String message;

  @override
  String toString() => message;
}

/// 一个待索引的视频文件。relativePath 必须是库根下的规范相对路径。
class MediaFileCandidate {
  const MediaFileCandidate({
    required this.rootKey,
    required this.relativePath,
    required this.name,
    required this.size,
    required this.modifiedMs,
    this.subtitlePath = '',
    this.nfoPath = '',
    this.posterPath = '',
    this.nfoTitle = '',
    this.nfoYear = 0,
    this.nfoSeason = 0,
    this.nfoEpisode = 0,
  });

  final String rootKey;
  final String relativePath;
  final String name;
  final int size;
  final int modifiedMs;
  final String subtitlePath;
  final String nfoPath;
  final String posterPath;
  final String nfoTitle;
  final int nfoYear;
  final int nfoSeason;
  final int nfoEpisode;
}

/// 宿主提供的目录扫描源；测试可用内存源。rootKey 必须稳定（如目录 id）。
abstract interface class MediaScanSource {
  String get rootKey;

  /// 供界面展示的目录名（不含绝对路径）。
  String get rootLabel;

  /// 选定目录的绝对根；只用于解析资源，不进入身份。
  String get rootPath;

  /// 在列出文件前确认目录是否可达、可读、已授权。
  Future<MediaRootProbe> probe();

  /// 只列普通文件；实现方必须 followLinks=false，且不得越过选定根目录。
  /// 根级不可达/权限失效时抛出 [MediaScanSourceException]。
  Stream<MediaFileCandidate> list();
}

class MediaScanIssue {
  const MediaScanIssue({required this.rootKey, required this.message});

  final String rootKey;
  final String message;

  Map<String, dynamic> toJson() => {'rootKey': rootKey, 'message': message};
}

/// 疑似移动：旧资源已消失，新资源大小与修改时间一致。只是候选，需用户确认。
class MediaMoveCandidate {
  const MediaMoveCandidate({
    required this.oldResourceRef,
    required this.oldFileKey,
    required this.oldTitle,
    required this.oldEpisodeToken,
    required this.oldVersionLabel,
    required this.newResourceRef,
    required this.newFileKey,
    required this.newRootKey,
    required this.fingerprint,
  });

  final String oldResourceRef;
  final String oldFileKey;
  final String oldTitle;
  final String oldEpisodeToken;
  final String oldVersionLabel;
  final String newResourceRef;
  final String newFileKey;
  final String newRootKey;
  final String fingerprint;

  String get key => '$oldResourceRef|$newResourceRef';
}

class RetiredMediaIdentity {
  const RetiredMediaIdentity({
    required this.resourceRef,
    required this.workId,
    required this.versionId,
    required this.title,
    required this.year,
    required this.season,
    required this.episode,
    required this.episodeToken,
    required this.versionLabel,
    this.removedAtMs = 0,
  });

  final String resourceRef;
  final String workId;
  final String versionId;
  final String title;
  final int year;
  final int season;
  final int episode;
  final String episodeToken;
  final String versionLabel;
  final int removedAtMs;

  Map<String, dynamic> toJson() => {
    'resourceRef': resourceRef,
    'workId': workId,
    'versionId': versionId,
    'title': title,
    'year': year,
    'season': season,
    'episode': episode,
    'episodeToken': episodeToken,
    'versionLabel': versionLabel,
    'removedAtMs': removedAtMs,
  };

  static RetiredMediaIdentity? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final resourceRef = (map['resourceRef'] ?? '').toString();
    final workId = (map['workId'] ?? '').toString();
    if (resourceRef.isEmpty || workId.isEmpty) return null;
    return RetiredMediaIdentity(
      resourceRef: resourceRef,
      workId: workId,
      versionId: (map['versionId'] ?? '').toString(),
      title: (map['title'] ?? '').toString(),
      year: (map['year'] as num?)?.toInt() ?? 0,
      season: (map['season'] as num?)?.toInt() ?? 0,
      episode: (map['episode'] as num?)?.toInt() ?? 0,
      episodeToken: (map['episodeToken'] ?? '').toString(),
      versionLabel: (map['versionLabel'] ?? '').toString(),
      removedAtMs: (map['removedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class MediaCorrection {
  const MediaCorrection.renameWork({
    required this.workId,
    required this.title,
    required this.year,
    this.season = 0,
    this.episode = 0,
    this.memberId = '',
  }) : kind = MediaCorrectionKind.renameWork,
       sourceWorkId = '',
       resourceRef = '',
       sourceResourceRef = '';

  const MediaCorrection.mergeWorks({
    required this.workId,
    required this.sourceWorkId,
    this.memberId = '',
  }) : kind = MediaCorrectionKind.mergeWorks,
       title = '',
       year = 0,
       season = 0,
       episode = 0,
       resourceRef = '',
       sourceResourceRef = '';

  const MediaCorrection.splitVersion({
    required this.resourceRef,
    required this.workId,
    required this.title,
    required this.year,
    this.season = 0,
    this.episode = 0,
    this.memberId = '',
  }) : kind = MediaCorrectionKind.splitVersion,
       sourceWorkId = '',
       sourceResourceRef = '';

  const MediaCorrection.unlinkVersion({
    required this.resourceRef,
    required this.workId,
    this.memberId = '',
  }) : kind = MediaCorrectionKind.unlinkVersion,
       sourceWorkId = '',
       title = '',
       year = 0,
       season = 0,
       episode = 0,
       sourceResourceRef = '';

  /// 用户确认“旧资源已移动到新资源”，把旧作品/版本身份转给新文件。
  const MediaCorrection.confirmMove({
    required this.resourceRef,
    required this.sourceResourceRef,
    this.memberId = '',
  }) : kind = MediaCorrectionKind.confirmMove,
       workId = '',
       sourceWorkId = '',
       title = '',
       year = 0,
       season = 0,
       episode = 0;

  final MediaCorrectionKind kind;
  final String workId;
  final String sourceWorkId;
  final String resourceRef;
  final String sourceResourceRef;
  final String title;
  final int year;
  final int season;
  final int episode;

  /// 执行纠错的成员；纠错是库级共享元数据，但保留归属便于审计。
  final String memberId;

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'workId': workId,
    if (sourceWorkId.isNotEmpty) 'sourceWorkId': sourceWorkId,
    if (resourceRef.isNotEmpty) 'resourceRef': resourceRef,
    if (sourceResourceRef.isNotEmpty) 'sourceResourceRef': sourceResourceRef,
    if (title.isNotEmpty) 'title': title,
    'year': year,
    'season': season,
    'episode': episode,
    if (memberId.isNotEmpty) 'memberId': memberId,
  };

  static MediaCorrection? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final kindName = (map['kind'] ?? '').toString();
    MediaCorrectionKind? kind;
    for (final value in MediaCorrectionKind.values) {
      if (value.name == kindName) kind = value;
    }
    if (kind == null) return null;
    final workId = (map['workId'] ?? '').toString();
    final sourceWorkId = (map['sourceWorkId'] ?? '').toString();
    final resourceRef = (map['resourceRef'] ?? '').toString();
    final sourceResourceRef = (map['sourceResourceRef'] ?? '').toString();
    final title = (map['title'] ?? '').toString();
    final year = (map['year'] as num?)?.toInt() ?? 0;
    final season = (map['season'] as num?)?.toInt() ?? 0;
    final episode = (map['episode'] as num?)?.toInt() ?? 0;
    final memberId = (map['memberId'] ?? '').toString();
    switch (kind) {
      case MediaCorrectionKind.renameWork:
        if (workId.isEmpty || title.trim().isEmpty) return null;
        return MediaCorrection.renameWork(
          workId: workId,
          title: title,
          year: year,
          season: season,
          episode: episode,
          memberId: memberId,
        );
      case MediaCorrectionKind.mergeWorks:
        if (workId.isEmpty || sourceWorkId.isEmpty) return null;
        return MediaCorrection.mergeWorks(
          workId: workId,
          sourceWorkId: sourceWorkId,
          memberId: memberId,
        );
      case MediaCorrectionKind.splitVersion:
        if (resourceRef.isEmpty || title.trim().isEmpty) return null;
        return MediaCorrection.splitVersion(
          resourceRef: resourceRef,
          workId: workId,
          title: title,
          year: year,
          season: season,
          episode: episode,
          memberId: memberId,
        );
      case MediaCorrectionKind.unlinkVersion:
        if (resourceRef.isEmpty) return null;
        return MediaCorrection.unlinkVersion(
          resourceRef: resourceRef,
          workId: workId,
          memberId: memberId,
        );
      case MediaCorrectionKind.confirmMove:
        if (resourceRef.isEmpty || sourceResourceRef.isEmpty) return null;
        return MediaCorrection.confirmMove(
          resourceRef: resourceRef,
          sourceResourceRef: sourceResourceRef,
          memberId: memberId,
        );
    }
  }
}

enum MediaCorrectionKind {
  renameWork,
  mergeWorks,
  splitVersion,
  unlinkVersion,
  confirmMove,
}

class LocalMediaEntry {
  const LocalMediaEntry({
    required this.resourceRef,
    required this.fileKey,
    required this.rootKey,
    required this.path,
    required this.title,
    required this.versionLabel,
    required this.workId,
    required this.versionId,
    this.relativePath = '',
    this.rootLabel = '',
    this.year = 0,
    this.season = 0,
    this.episode = 0,
    this.episodeToken = '',
    this.size = 0,
    this.modifiedMs = 0,
    this.subtitlePath = '',
    this.nfoPath = '',
    this.posterPath = '',
    this.titleFromNfo = false,
  });

  final String resourceRef;

  /// 规范文件身份：`<rootKey>|<规范相对路径>`。
  final String fileKey;
  final String rootKey;
  final String rootLabel;

  /// 库根下的规范相对路径；仅用于展示与迁移，不单独充当身份。
  final String relativePath;

  /// 仅用于宿主解析资源，不作为身份，不写入播放请求或备份。
  final String path;
  final String title;
  final String versionLabel;
  final String workId;
  final String versionId;
  final int year;
  final int season;
  final int episode;
  final String episodeToken;
  final int size;
  final int modifiedMs;
  final String subtitlePath;
  final String nfoPath;
  final String posterPath;
  final bool titleFromNfo;

  String get fingerprint => '$size|$modifiedMs';

  LocalMediaEntry copyWith({
    String? fileKey,
    String? path,
    String? rootKey,
    String? rootLabel,
    String? relativePath,
    String? title,
    int? year,
    int? season,
    int? episode,
    String? episodeToken,
    String? workId,
    String? versionId,
    String? resourceRef,
    int? size,
    int? modifiedMs,
    String? versionLabel,
    String? subtitlePath,
    String? nfoPath,
    String? posterPath,
    bool? titleFromNfo,
  }) => LocalMediaEntry(
    resourceRef: resourceRef ?? this.resourceRef,
    fileKey: fileKey ?? this.fileKey,
    rootKey: rootKey ?? this.rootKey,
    rootLabel: rootLabel ?? this.rootLabel,
    relativePath: relativePath ?? this.relativePath,
    path: path ?? this.path,
    title: title ?? this.title,
    versionLabel: versionLabel ?? this.versionLabel,
    workId: workId ?? this.workId,
    versionId: versionId ?? this.versionId,
    year: year ?? this.year,
    season: season ?? this.season,
    episode: episode ?? this.episode,
    episodeToken: episodeToken ?? this.episodeToken,
    size: size ?? this.size,
    modifiedMs: modifiedMs ?? this.modifiedMs,
    subtitlePath: subtitlePath ?? this.subtitlePath,
    nfoPath: nfoPath ?? this.nfoPath,
    posterPath: posterPath ?? this.posterPath,
    titleFromNfo: titleFromNfo ?? this.titleFromNfo,
  );

  Map<String, dynamic> toJson() => {
    'resourceRef': resourceRef,
    'fileKey': fileKey,
    'rootKey': rootKey,
    'rootLabel': rootLabel,
    'relativePath': relativePath,
    'path': path,
    'title': title,
    'versionLabel': versionLabel,
    'workId': workId,
    'versionId': versionId,
    'year': year,
    'season': season,
    'episode': episode,
    'episodeToken': episodeToken,
    'size': size,
    'modifiedMs': modifiedMs,
    'subtitlePath': subtitlePath,
    'nfoPath': nfoPath,
    'posterPath': posterPath,
    'titleFromNfo': titleFromNfo,
  };

  static LocalMediaEntry? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final resourceRef = (map['resourceRef'] ?? '').toString();
    final workId = (map['workId'] ?? '').toString();
    if (resourceRef.isEmpty || workId.isEmpty) return null;
    final fileKey = (map['fileKey'] ?? '').toString();
    final relativePath = (map['relativePath'] ?? '').toString();
    return LocalMediaEntry(
      resourceRef: resourceRef,
      fileKey: fileKey,
      rootKey: (map['rootKey'] ?? '').toString(),
      rootLabel: (map['rootLabel'] ?? '').toString(),
      relativePath: relativePath.isEmpty
          ? _relativeOfFileKey(fileKey)
          : relativePath,
      path: (map['path'] ?? '').toString(),
      title: (map['title'] ?? '').toString(),
      versionLabel: (map['versionLabel'] ?? '').toString(),
      workId: workId,
      versionId: (map['versionId'] ?? '').toString(),
      year: (map['year'] as num?)?.toInt() ?? 0,
      season: (map['season'] as num?)?.toInt() ?? 0,
      episode: (map['episode'] as num?)?.toInt() ?? 0,
      episodeToken: (map['episodeToken'] ?? '').toString(),
      size: (map['size'] as num?)?.toInt() ?? 0,
      modifiedMs: (map['modifiedMs'] as num?)?.toInt() ?? 0,
      subtitlePath: (map['subtitlePath'] ?? '').toString(),
      nfoPath: (map['nfoPath'] ?? '').toString(),
      posterPath: (map['posterPath'] ?? '').toString(),
      titleFromNfo: map['titleFromNfo'] == true,
    );
  }
}

class LocalMediaWork {
  const LocalMediaWork({
    required this.workId,
    required this.title,
    required this.year,
    required this.versions,
  });

  final String workId;
  final String title;
  final int year;
  final List<LocalMediaEntry> versions;

  int get season => versions.first.season;
  int get episode => versions.first.episode;
  String get episodeToken => versions.first.episodeToken;
  String get versionLabel => versions.first.versionLabel;
  bool get multiRoot =>
      versions.map((entry) => entry.rootKey).toSet().length > 1;
}

class LocalMediaIndex {
  const LocalMediaIndex({
    required this.libraryId,
    required this.entries,
    required this.corrections,
    required this.aliases,
    required this.updatedAtMs,
    this.retired = const {},
    this.ignoredMoves = const {},
    this.roots = const [],
    this.migrationNotices = const [],
  });

  static const int schemaVersion = 2;

  final String libraryId;
  final List<LocalMediaEntry> entries;
  final List<MediaCorrection> corrections;

  /// 合并/拆分/取消关联后的旧 workId → 新 workId，供宿主迁移进度。
  final Map<String, String> aliases;

  /// 已从索引移除、仍可供“确认移动”转交身份的原资源快照。
  final Map<String, RetiredMediaIdentity> retired;

  /// 用户明确忽略的移动候选 `${oldRef}|${newRef}`。
  final Set<String> ignoredMoves;

  /// 各根目录最后一次扫描状态；离线根保留这里的状态与上一索引。
  final List<MediaRootStatus> roots;

  /// 旧索引迁移提示；不自动替用户做纠错归属决定。
  final List<String> migrationNotices;

  final int updatedAtMs;

  Map<String, String> get filePaths => {
    for (final entry in entries) entry.resourceRef: entry.path,
  };

  Map<String, MediaRootStatus> get rootStatusByKey => {
    for (final status in roots) status.rootKey: status,
  };

  String resolveWorkId(String workId) {
    var current = workId;
    for (var i = 0; i < 8; i++) {
      final next = aliases[current];
      if (next == null || next == current) return current;
      current = next;
    }
    return current;
  }

  LocalMediaEntry? entryByResource(String resourceRef) {
    for (final entry in entries) {
      if (entry.resourceRef == resourceRef) return entry;
    }
    return null;
  }

  List<LocalMediaWork> get works {
    final groups = <String, List<LocalMediaEntry>>{};
    for (final entry in entries) {
      final key = '${entry.workId}|${entry.episodeToken}';
      groups.putIfAbsent(key, () => []).add(entry);
    }
    final out = <LocalMediaWork>[];
    for (final group in groups.values) {
      group.sort((a, b) {
        final byVersion = a.versionLabel.compareTo(b.versionLabel);
        if (byVersion != 0) return byVersion;
        return a.rootKey.compareTo(b.rootKey);
      });
      final first = group.first;
      out.add(
        LocalMediaWork(
          workId: first.workId,
          title: first.title,
          year: first.year,
          versions: List<LocalMediaEntry>.unmodifiable(group),
        ),
      );
    }
    out.sort((a, b) {
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (byTitle != 0) return byTitle;
      final byYear = a.year.compareTo(b.year);
      if (byYear != 0) return byYear;
      final bySeason = a.season.compareTo(b.season);
      if (bySeason != 0) return bySeason;
      return a.episode.compareTo(b.episode);
    });
    return out;
  }

  LocalMediaIndex copyWith({
    List<LocalMediaEntry>? entries,
    List<MediaCorrection>? corrections,
    Map<String, String>? aliases,
    Map<String, RetiredMediaIdentity>? retired,
    Set<String>? ignoredMoves,
    List<MediaRootStatus>? roots,
    List<String>? migrationNotices,
    int? updatedAtMs,
  }) => LocalMediaIndex(
    libraryId: libraryId,
    entries: entries ?? this.entries,
    corrections: corrections ?? this.corrections,
    aliases: aliases ?? this.aliases,
    retired: retired ?? this.retired,
    ignoredMoves: ignoredMoves ?? this.ignoredMoves,
    roots: roots ?? this.roots,
    migrationNotices: migrationNotices ?? this.migrationNotices,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'libraryId': libraryId,
    'entries': [for (final entry in entries) entry.toJson()],
    'corrections': [for (final item in corrections) item.toJson()],
    'aliases': aliases,
    'retired': [for (final item in retired.values) item.toJson()],
    'ignoredMoves': ignoredMoves.toList(growable: false),
    'roots': [for (final status in roots) status.toJson()],
    'migrationNotices': migrationNotices,
    'updatedAtMs': updatedAtMs,
  };

  static LocalMediaIndex? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);
    final version = map['schemaVersion'];
    if (version == 1) return _migrateV1(map);
    if (version != schemaVersion) return null;
    final libraryId = (map['libraryId'] ?? '').toString();
    if (libraryId.isEmpty) return null;
    final entries = <LocalMediaEntry>[];
    final rawEntries = map['entries'];
    if (rawEntries is! List) return null;
    for (final item in rawEntries) {
      final entry = LocalMediaEntry.tryFromJson(item);
      if (entry == null) return null;
      entries.add(entry);
    }
    final corrections = <MediaCorrection>[];
    final rawCorrections = map['corrections'];
    if (rawCorrections is List) {
      for (final item in rawCorrections) {
        final correction = MediaCorrection.tryFromJson(item);
        if (correction != null) corrections.add(correction);
      }
    }
    final aliases = <String, String>{};
    final rawAliases = map['aliases'];
    if (rawAliases is Map) {
      for (final item in rawAliases.entries) {
        final key = item.key.toString();
        final value = item.value?.toString() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) aliases[key] = value;
      }
    }
    final retired = <String, RetiredMediaIdentity>{};
    final rawRetired = map['retired'];
    if (rawRetired is List) {
      for (final item in rawRetired) {
        final identity = RetiredMediaIdentity.tryFromJson(item);
        if (identity != null) retired[identity.resourceRef] = identity;
      }
    }
    final ignoredMoves = <String>{};
    final rawIgnored = map['ignoredMoves'];
    if (rawIgnored is List) {
      for (final item in rawIgnored) {
        final value = item.toString();
        if (value.isNotEmpty) ignoredMoves.add(value);
      }
    }
    final roots = <MediaRootStatus>[];
    final rawRoots = map['roots'];
    if (rawRoots is List) {
      for (final item in rawRoots) {
        final status = MediaRootStatus.tryFromJson(item);
        if (status != null) roots.add(status);
      }
    }
    final notices = <String>[];
    final rawNotices = map['migrationNotices'];
    if (rawNotices is List) {
      for (final item in rawNotices) {
        final value = item.toString();
        if (value.isNotEmpty) notices.add(value);
      }
    }
    return LocalMediaIndex(
      libraryId: libraryId,
      entries: List<LocalMediaEntry>.unmodifiable(entries),
      corrections: List<MediaCorrection>.unmodifiable(corrections),
      aliases: Map<String, String>.unmodifiable(aliases),
      retired: Map<String, RetiredMediaIdentity>.unmodifiable(retired),
      ignoredMoves: Set<String>.unmodifiable(ignoredMoves),
      roots: List<MediaRootStatus>.unmodifiable(roots),
      migrationNotices: List<String>.unmodifiable(notices),
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  /// v1 → v2：把仅按相对路径的身份升级为“根目录 + 相对路径”。
  ///
  /// 迁移可重复：v2 数据不会再进入这里。旧纠错只按唯一资源引用改写；
  /// 无法唯一对应的纠错保留原文并写入提示，绝不强行套到另一个根的文件。
  static LocalMediaIndex? _migrateV1(Map<String, dynamic> map) {
    final libraryId = (map['libraryId'] ?? '').toString();
    if (libraryId.isEmpty) return null;
    final rawEntries = map['entries'];
    if (rawEntries is! List) return null;
    final entries = <LocalMediaEntry>[];
    final refMap = <String, String>{};
    final ambiguity = <String>{};
    final rootKeys = <String>{};
    for (final item in rawEntries) {
      final old = LocalMediaEntry.tryFromJson(item);
      if (old == null) return null;
      final relative = old.relativePath.isNotEmpty
          ? old.relativePath
          : _relativeOfFileKey(old.fileKey);
      final rootKey = old.rootKey.trim();
      if (rootKey.isNotEmpty) rootKeys.add(rootKey);
      final fileKey = buildFileKey(rootKey: rootKey, relativePath: relative);
      final resourceRef = buildResourceRef(fileKey);
      if (refMap.containsKey(old.resourceRef) &&
          refMap[old.resourceRef] != resourceRef) {
        ambiguity.add(old.resourceRef);
      }
      refMap[old.resourceRef] = resourceRef;
      entries.add(
        old.copyWith(
          fileKey: fileKey,
          relativePath: relative,
          resourceRef: resourceRef,
          versionId: buildVersionId(fileKey),
        ),
      );
    }
    final corrections = <MediaCorrection>[];
    var unresolved = 0;
    final rawCorrections = map['corrections'];
    if (rawCorrections is List) {
      for (final item in rawCorrections) {
        final correction = MediaCorrection.tryFromJson(item);
        if (correction == null) continue;
        if (correction.resourceRef.isEmpty) {
          corrections.add(correction);
          continue;
        }
        final mapped = refMap[correction.resourceRef];
        if (mapped == null || ambiguity.contains(correction.resourceRef)) {
          unresolved++;
          // 无法唯一对应时保留原纠错，但它的旧资源引用不会匹配任何新条目，
          // 绝不会被强行套到另一个根的文件上。
          corrections.add(correction);
          continue;
        }
        corrections.add(_rewriteCorrectionRef(correction, mapped));
      }
    }
    final aliases = <String, String>{};
    final rawAliases = map['aliases'];
    if (rawAliases is Map) {
      for (final item in rawAliases.entries) {
        final key = item.key.toString();
        final value = item.value?.toString() ?? '';
        if (key.isNotEmpty && value.isNotEmpty) aliases[key] = value;
      }
    }
    final notices = <String>[
      '旧索引已升级为按根目录区分的文件身份。',
      if (rootKeys.length > 1) '旧索引含多个目录：请在扫描后核对同名文件的纠错归属。',
      if (unresolved > 0) '$unresolved 条旧纠错无法唯一对应，已保留原索引但不自动套用。',
    ];
    final roots = [
      for (final rootKey in rootKeys)
        MediaRootStatus(
          rootKey: rootKey,
          label: '',
          state: MediaRootState.unknown,
          message: '来自旧索引，目录状态需重新扫描',
          discovered: entries.where((entry) => entry.rootKey == rootKey).length,
        ),
    ];
    return LocalMediaIndex(
      libraryId: libraryId,
      entries: List<LocalMediaEntry>.unmodifiable(entries),
      corrections: List<MediaCorrection>.unmodifiable(corrections),
      aliases: Map<String, String>.unmodifiable(aliases),
      retired: const {},
      ignoredMoves: const {},
      roots: List<MediaRootStatus>.unmodifiable(roots),
      migrationNotices: List<String>.unmodifiable(notices),
      updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  static MediaCorrection _rewriteCorrectionRef(
    MediaCorrection correction,
    String resourceRef,
  ) {
    switch (correction.kind) {
      case MediaCorrectionKind.renameWork:
      case MediaCorrectionKind.mergeWorks:
        return correction;
      case MediaCorrectionKind.splitVersion:
        return MediaCorrection.splitVersion(
          resourceRef: resourceRef,
          workId: correction.workId,
          title: correction.title,
          year: correction.year,
          season: correction.season,
          episode: correction.episode,
          memberId: correction.memberId,
        );
      case MediaCorrectionKind.unlinkVersion:
        return MediaCorrection.unlinkVersion(
          resourceRef: resourceRef,
          workId: correction.workId,
          memberId: correction.memberId,
        );
      case MediaCorrectionKind.confirmMove:
        return MediaCorrection.confirmMove(
          resourceRef: resourceRef,
          sourceResourceRef: correction.sourceResourceRef,
          memberId: correction.memberId,
        );
    }
  }
}

class MediaScanReport {
  const MediaScanReport({
    required this.index,
    required this.discovered,
    required this.reused,
    required this.parsed,
    required this.removed,
    required this.moveCandidates,
    required this.issues,
    required this.rootResults,
    required this.canceled,
    required this.complete,
    required this.firstBatchCount,
    required this.elapsedMs,
  });

  final LocalMediaIndex index;
  final int discovered;
  final int reused;
  final int parsed;

  /// 仅在完整成功扫描的根下认定删除。
  final int removed;
  final List<MediaMoveCandidate> moveCandidates;
  final List<MediaScanIssue> issues;
  final List<MediaRootStatus> rootResults;
  final bool canceled;

  /// 所有根都完整成功且未取消；只有此时页面才把结果当作完整索引提交。
  final bool complete;
  final int firstBatchCount;
  final int elapsedMs;

  List<MediaRootStatus> get unavailableRoots => [
    for (final status in rootResults)
      if (!status.state.isAvailable) status,
  ];
}

typedef MediaScanProgress = ({
  int discovered,
  int reused,
  int parsed,
  int firstBatchCount,
});

class LocalMediaIndexer {
  const LocalMediaIndexer();

  Future<MediaScanReport> scan({
    required String libraryId,
    required List<MediaScanSource> sources,
    LocalMediaIndex? previous,
    List<MediaCorrection> corrections = const [],
    int batchSize = 60,
    bool Function()? isCanceled,
    void Function(MediaScanProgress progress)? onProgress,
    void Function(List<LocalMediaEntry> firstBatch)? onFirstBatch,
    int Function()? nowMs,
  }) async {
    final clock = nowMs ?? () => DateTime.now().millisecondsSinceEpoch;
    final started = clock();
    final prevEntries = previous?.entries ?? const <LocalMediaEntry>[];
    final prevByFileKey = {
      for (final entry in prevEntries) entry.fileKey: entry,
    };
    final prevByRoot = <String, List<LocalMediaEntry>>{};
    for (final entry in prevEntries) {
      prevByRoot.putIfAbsent(entry.rootKey, () => []).add(entry);
    }
    final prevStatuses = <String, MediaRootStatus>{
      for (final status in previous?.roots ?? const <MediaRootStatus>[])
        status.rootKey: status,
    };
    final committed = <LocalMediaEntry>[];
    final issues = <MediaScanIssue>[];
    final rootResults = <MediaRootStatus>[];
    final moveCandidates = <MediaMoveCandidate>[];
    var discovered = 0;
    var reused = 0;
    var parsed = 0;
    var removed = 0;
    var firstBatchCount = 0;
    var canceled = false;
    var allRootsComplete = true;

    void flushProgress() {
      onProgress?.call((
        discovered: discovered,
        reused: reused,
        parsed: parsed,
        firstBatchCount: firstBatchCount,
      ));
    }

    for (final source in sources) {
      if (canceled) break;
      final rootKey = source.rootKey;
      final rootLabel = source.rootLabel;
      final prevForRoot = prevByRoot[rootKey] ?? const <LocalMediaEntry>[];
      MediaRootProbe probe;
      try {
        probe = await source.probe();
      } catch (error) {
        probe = MediaRootProbe(MediaRootState.unreachable, '$error');
      }
      if (!probe.state.isComplete) {
        rootResults.add(
          MediaRootStatus(
            rootKey: rootKey,
            label: rootLabel,
            state: probe.state,
            message: probe.message,
            discovered: prevForRoot.length,
            scannedAtMs: clock(),
          ),
        );
        if (probe.state != MediaRootState.userRemoved) {
          allRootsComplete = false;
        }
        issues.add(
          MediaScanIssue(
            rootKey: rootKey,
            message: probe.message.isEmpty ? probe.state.name : probe.message,
          ),
        );
        committed.addAll(prevForRoot);
        continue;
      }

      final rootEntries = <LocalMediaEntry>[];
      final seen = <String>{};
      var rootDiscovered = 0;
      MediaRootState finalState = MediaRootState.scanned;
      String failureMessage = '';
      try {
        await for (final candidate in source.list()) {
          if (isCanceled?.call() ?? false) {
            canceled = true;
            break;
          }
          final relative = normalizeRelativePath(candidate.relativePath);
          if (relative == null || !isLocalVideoName(candidate.name)) continue;
          final fileKey = buildFileKey(
            rootKey: candidate.rootKey,
            relativePath: relative,
          );
          if (!seen.add(fileKey)) {
            issues.add(
              MediaScanIssue(
                rootKey: rootKey,
                message: '同一相对路径重复出现，已跳过重复条目：$relative',
              ),
            );
            continue;
          }
          rootDiscovered++;
          discovered++;
          final old = prevByFileKey[fileKey];
          LocalMediaEntry entry;
          if (old != null &&
              old.fingerprint == '${candidate.size}|${candidate.modifiedMs}') {
            entry = old.copyWith(
              rootLabel: rootLabel,
              path: _joinPath(source, relative),
              subtitlePath: candidate.subtitlePath,
              nfoPath: candidate.nfoPath,
              posterPath: candidate.posterPath,
            );
            reused++;
          } else {
            entry = _buildEntry(
              libraryId: libraryId,
              source: source,
              candidate: candidate,
              relativePath: relative,
            );
            parsed++;
          }
          rootEntries.add(entry);
          if (discovered % batchSize == 0) {
            if (firstBatchCount == 0) {
              firstBatchCount = committed.length + rootEntries.length;
              onFirstBatch?.call(
                List<LocalMediaEntry>.unmodifiable([
                  ...committed,
                  ...rootEntries,
                ]),
              );
            }
            flushProgress();
            await Future<void>.delayed(Duration.zero);
          }
        }
      } on MediaScanSourceException catch (error) {
        finalState = error.state;
        failureMessage = error.message;
      } catch (error) {
        finalState = MediaRootState.unreachable;
        failureMessage = '$error';
      }

      if (canceled) {
        // 取消：本轮任何根都不提交，页面必须继续使用上一索引。
        rootResults.add(
          MediaRootStatus(
            rootKey: rootKey,
            label: rootLabel,
            state: MediaRootState.canceled,
            message: '扫描已取消',
            discovered: rootDiscovered,
            scannedAtMs: clock(),
          ),
        );
        break;
      }

      if (finalState.isComplete) {
        if (rootEntries.isEmpty) finalState = MediaRootState.empty;
        rootResults.add(
          MediaRootStatus(
            rootKey: rootKey,
            label: rootLabel,
            state: finalState,
            message: failureMessage,
            discovered: rootEntries.length,
            scannedAtMs: clock(),
          ),
        );
        committed.addAll(rootEntries);
        for (final old in prevForRoot) {
          if (seen.contains(old.fileKey)) continue;
          removed++;
          moveCandidates.addAll(
            _moveCandidatesFor(
              old: old,
              newEntries: rootEntries,
              previousFileKeys: prevByFileKey.keys.toSet(),
            ),
          );
        }
      } else {
        // 部分失败/不可达：保留该根上一索引，仅补充新发现的条目。
        allRootsComplete = false;
        final running = <String, LocalMediaEntry>{};
        for (final entry in rootEntries) {
          running[entry.fileKey] = entry;
        }
        for (final old in prevForRoot) {
          running.putIfAbsent(old.fileKey, () => old);
        }
        committed.addAll(running.values);
        rootResults.add(
          MediaRootStatus(
            rootKey: rootKey,
            label: rootLabel,
            state: finalState,
            message: failureMessage,
            discovered: rootEntries.length,
            scannedAtMs: clock(),
          ),
        );
        issues.add(
          MediaScanIssue(
            rootKey: rootKey,
            message: failureMessage.isEmpty
                ? finalState.name
                : '$failureMessage（已保留上一索引）',
          ),
        );
      }
    }

    // 未扫描到的根（例如中途取消后剩余的根）沿用旧状态与旧条目。
    final handledRoots = rootResults.map((status) => status.rootKey).toSet();
    for (final entry in prevEntries) {
      if (!handledRoots.contains(entry.rootKey) &&
          !committed.any((item) => item.fileKey == entry.fileKey)) {
        committed.add(entry);
      }
    }
    for (final status in prevStatuses.values) {
      if (!handledRoots.contains(status.rootKey)) {
        rootResults.add(status);
        if (!status.state.isAvailable) allRootsComplete = false;
      }
    }

    if (canceled) {
      // 取消后索引本身不变；仅在报告里给出各根状态供页面提示。
      return MediaScanReport(
        index:
            previous ??
            LocalMediaIndex(
              libraryId: libraryId,
              entries: const [],
              corrections: const [],
              aliases: const {},
              updatedAtMs: started,
            ),
        discovered: discovered,
        reused: reused,
        parsed: parsed,
        removed: 0,
        moveCandidates: const [],
        issues: List<MediaScanIssue>.unmodifiable(issues),
        rootResults: List<MediaRootStatus>.unmodifiable(rootResults),
        canceled: true,
        complete: false,
        firstBatchCount: firstBatchCount,
        elapsedMs: clock() - started,
      );
    }

    final removedEntries = [
      for (final entry in prevEntries)
        if (!committed.any((item) => item.fileKey == entry.fileKey)) entry,
    ];
    final retired = <String, RetiredMediaIdentity>{...?previous?.retired};
    for (final entry in removedEntries) {
      retired[entry.resourceRef] = RetiredMediaIdentity(
        resourceRef: entry.resourceRef,
        workId: entry.workId,
        versionId: entry.versionId,
        title: entry.title,
        year: entry.year,
        season: entry.season,
        episode: entry.episode,
        episodeToken: entry.episodeToken,
        versionLabel: entry.versionLabel,
        removedAtMs: clock(),
      );
    }
    while (retired.length > 500) {
      retired.remove(retired.keys.first);
    }

    final allCorrections = <MediaCorrection>[
      ...?previous?.corrections,
      ...corrections,
    ];
    final ignored = <String>{...?previous?.ignoredMoves};
    final applied = applyCorrections(
      entries: committed,
      corrections: allCorrections,
      libraryId: libraryId,
      aliases: <String, String>{...?previous?.aliases},
      retired: retired,
      ignoredMoves: ignored,
    );
    final visibleMoves = [
      for (final candidate in moveCandidates)
        if (!ignored.contains(candidate.key)) candidate,
    ];
    final index = LocalMediaIndex(
      libraryId: libraryId,
      entries: List<LocalMediaEntry>.unmodifiable(applied.entries),
      corrections: List<MediaCorrection>.unmodifiable(allCorrections),
      aliases: Map<String, String>.unmodifiable(applied.aliases),
      retired: Map<String, RetiredMediaIdentity>.unmodifiable(applied.retired),
      ignoredMoves: Set<String>.unmodifiable(ignored),
      roots: List<MediaRootStatus>.unmodifiable(_dedupeRoots(rootResults)),
      migrationNotices: previous?.migrationNotices ?? const <String>[],
      updatedAtMs: clock(),
    );
    if (firstBatchCount == 0 && committed.isNotEmpty) {
      firstBatchCount = committed.length;
      onFirstBatch?.call(List<LocalMediaEntry>.unmodifiable(committed));
    }
    flushProgress();
    return MediaScanReport(
      index: index,
      discovered: discovered,
      reused: reused,
      parsed: parsed,
      removed: removed,
      moveCandidates: List<MediaMoveCandidate>.unmodifiable(visibleMoves),
      issues: List<MediaScanIssue>.unmodifiable(issues),
      rootResults: List<MediaRootStatus>.unmodifiable(rootResults),
      canceled: false,
      complete: allRootsComplete,
      firstBatchCount: firstBatchCount,
      elapsedMs: clock() - started,
    );
  }

  static List<MediaRootStatus> _dedupeRoots(List<MediaRootStatus> roots) {
    final byKey = <String, MediaRootStatus>{};
    for (final status in roots) {
      byKey[status.rootKey] = status;
    }
    return byKey.values.toList();
  }

  /// 旧资源消失、新资源出现且大小+修改时间一致 → 只生成候选，不迁移身份。
  static List<MediaMoveCandidate> _moveCandidatesFor({
    required LocalMediaEntry old,
    required List<LocalMediaEntry> newEntries,
    required Set<String> previousFileKeys,
  }) {
    final out = <MediaMoveCandidate>[];
    for (final candidate in newEntries) {
      if (previousFileKeys.contains(candidate.fileKey)) continue;
      if (candidate.fingerprint != old.fingerprint) continue;
      if (candidate.fileKey == old.fileKey) continue;
      out.add(
        MediaMoveCandidate(
          oldResourceRef: old.resourceRef,
          oldFileKey: old.fileKey,
          oldTitle: old.title,
          oldEpisodeToken: old.episodeToken,
          oldVersionLabel: old.versionLabel,
          newResourceRef: candidate.resourceRef,
          newFileKey: candidate.fileKey,
          newRootKey: candidate.rootKey,
          fingerprint: candidate.fingerprint,
        ),
      );
    }
    return out;
  }
}

({
  List<LocalMediaEntry> entries,
  Map<String, String> aliases,
  Map<String, RetiredMediaIdentity> retired,
})
applyCorrections({
  required List<LocalMediaEntry> entries,
  required List<MediaCorrection> corrections,
  required String libraryId,
  Map<String, String> aliases = const {},
  Map<String, RetiredMediaIdentity> retired = const {},
  Set<String> ignoredMoves = const {},
}) {
  var current = List<LocalMediaEntry>.of(entries);
  final nextAliases = Map<String, String>.of(aliases);
  final nextRetired = Map<String, RetiredMediaIdentity>.of(retired);
  final claimedTargets = <String>{};
  for (final correction in corrections) {
    switch (correction.kind) {
      case MediaCorrectionKind.renameWork:
        current = [
          for (final entry in current)
            if (entry.workId == correction.workId)
              entry.copyWith(
                title: correction.title.trim(),
                year: correction.year,
                season: correction.season > 0
                    ? correction.season
                    : entry.season,
                episode: correction.episode > 0
                    ? correction.episode
                    : entry.episode,
                episodeToken: buildEpisodeToken(
                  correction.season > 0 ? correction.season : entry.season,
                  correction.episode > 0 ? correction.episode : entry.episode,
                ),
              )
            else
              entry,
        ];
      case MediaCorrectionKind.mergeWorks:
        if (correction.sourceWorkId == correction.workId) continue;
        LocalMediaEntry? targetEntry;
        for (final entry in current) {
          if (entry.workId == correction.workId) {
            targetEntry = entry;
            break;
          }
        }
        current = [
          for (final entry in current)
            if (entry.workId == correction.sourceWorkId)
              entry.copyWith(
                workId: correction.workId,
                title: targetEntry?.title,
                year: targetEntry?.year,
              )
            else
              entry,
        ];
        nextAliases[correction.sourceWorkId] = correction.workId;
      case MediaCorrectionKind.splitVersion:
        current = [
          for (final entry in current)
            if (entry.resourceRef == correction.resourceRef)
              entry.copyWith(
                workId: buildMediaWorkId(
                  libraryId: libraryId,
                  title: correction.title,
                  year: correction.year,
                ),
                title: correction.title.trim(),
                year: correction.year,
                season: correction.season,
                episode: correction.episode,
                episodeToken: buildEpisodeToken(
                  correction.season,
                  correction.episode,
                ),
              )
            else
              entry,
        ];
      case MediaCorrectionKind.unlinkVersion:
        current = [
          for (final entry in current)
            if (entry.resourceRef == correction.resourceRef)
              entry.copyWith(
                workId: buildStandaloneWorkId(
                  libraryId: libraryId,
                  resourceRef: correction.resourceRef,
                ),
                episodeToken: '',
                season: 0,
                episode: 0,
              )
            else
              entry,
        ];
      case MediaCorrectionKind.confirmMove:
        final identity = nextRetired[correction.sourceResourceRef];
        if (identity == null) continue;
        if (!claimedTargets.add(correction.resourceRef)) continue;
        current = [
          for (final entry in current)
            if (entry.resourceRef == correction.resourceRef)
              entry.copyWith(
                workId: identity.workId,
                versionId: identity.versionId,
                title: identity.title,
                year: identity.year,
                season: identity.season,
                episode: identity.episode,
                episodeToken: identity.episodeToken,
                versionLabel: identity.versionLabel,
              )
            else
              entry,
        ];
      // 保留 retired 快照：后续重扫会重建条目，纠错需要再次把身份转交过去。
    }
  }
  final deduped = <String, LocalMediaEntry>{
    for (final entry in current) entry.resourceRef: entry,
  };
  current = deduped.values.toList()
    ..sort((a, b) {
      final byWork = a.workId.compareTo(b.workId);
      if (byWork != 0) return byWork;
      final bySeason = a.season.compareTo(b.season);
      if (bySeason != 0) return bySeason;
      final byEpisode = a.episode.compareTo(b.episode);
      if (byEpisode != 0) return byEpisode;
      final byVersion = a.versionLabel.compareTo(b.versionLabel);
      if (byVersion != 0) return byVersion;
      return a.rootKey.compareTo(b.rootKey);
    });
  return (entries: current, aliases: nextAliases, retired: nextRetired);
}

class MediaPlaybackIntent {
  const MediaPlaybackIntent({
    required this.requestId,
    required this.memberId,
    required this.scopeKind,
    required this.mediaScopeId,
    required this.workId,
    required this.episodeToken,
    required this.versionId,
    required this.sourceKind,
    required this.resourceRef,
    required this.startPositionMs,
    required this.resumeMode,
    required this.allowRecord,
    required this.allowReport,
    required this.launchedAtMs,
    this.expectedDurationMs,
  });

  final String requestId;
  final String memberId;
  final String scopeKind;
  final String mediaScopeId;
  final String workId;
  final String episodeToken;
  final String versionId;
  final String sourceKind;
  final String resourceRef;
  final int startPositionMs;

  /// new | resume | fromStart | choose
  final String resumeMode;
  final bool allowRecord;
  final bool allowReport;
  final int launchedAtMs;
  final int? expectedDurationMs;

  Map<String, dynamic> toJson() => {
    'requestId': requestId,
    'memberId': memberId,
    'scopeKind': scopeKind,
    'mediaScopeId': mediaScopeId,
    'workId': workId,
    'episodeToken': episodeToken,
    'versionId': versionId,
    'sourceKind': sourceKind,
    'resourceRef': resourceRef,
    'startPositionMs': startPositionMs,
    'resumeMode': resumeMode,
    'allowRecord': allowRecord,
    'allowReport': allowReport,
    'launchedAtMs': launchedAtMs,
    if (expectedDurationMs != null) 'expectedDurationMs': expectedDurationMs,
  };
}

MediaPlaybackIntent buildMediaPlaybackIntent({
  required LocalMediaEntry entry,
  required String libraryId,
  required String memberId,
  required String requestId,
  required int launchedAtMs,
  int startPositionMs = 0,
  String? resumeMode,
  bool allowRecord = true,
  bool allowReport = false,
  int? expectedDurationMs,
}) {
  final position = startPositionMs < 0 ? 0 : startPositionMs;
  return MediaPlaybackIntent(
    requestId: requestId,
    memberId: memberId,
    scopeKind: 'mediaLibrary',
    mediaScopeId: libraryId,
    workId: entry.workId,
    episodeToken: entry.episodeToken,
    versionId: entry.versionId,
    sourceKind: 'mediaLibrary',
    resourceRef: entry.resourceRef,
    startPositionMs: position,
    resumeMode: resumeMode ?? (position > 0 ? 'resume' : 'new'),
    allowRecord: allowRecord,
    allowReport: allowReport,
    launchedAtMs: launchedAtMs,
    expectedDurationMs: expectedDurationMs,
  );
}

// --- 解析与稳定 id ---

String buildFileKey({required String rootKey, required String relativePath}) {
  final root = rootKey.trim().isEmpty ? 'legacy' : rootKey.trim();
  final relative =
      normalizeRelativePath(relativePath) ??
      relativePath.trim().replaceAll('\\', '/');
  return '$root|$relative';
}

String _relativeOfFileKey(String fileKey) {
  final index = fileKey.indexOf('|');
  if (index < 0) return fileKey;
  return fileKey.substring(index + 1);
}

String buildMediaWorkId({
  required String libraryId,
  required String title,
  required int year,
}) =>
    'library:$libraryId:${_stableId('w', '${title.trim().toLowerCase()}|$year')}';

String buildStandaloneWorkId({
  required String libraryId,
  required String resourceRef,
}) => 'library:$libraryId:s:${_stableId('s', resourceRef)}';

String buildEpisodeToken(int season, int episode) {
  if (season <= 0 || episode <= 0) return '';
  return 'S${season.toString().padLeft(2, '0')}'
      'E${episode.toString().padLeft(2, '0')}';
}

/// 版本与资源 id 都由完整文件身份（根+相对路径）派生，跨根不共用。
String buildVersionId(String fileKey) =>
    _stableId('v', fileKey.trim().toLowerCase());

String buildResourceRef(String fileKey) =>
    _stableId('r', fileKey.trim().toLowerCase());

typedef ParsedMediaName = ({
  String title,
  int year,
  int season,
  int episode,
  String versionLabel,
});

ParsedMediaName parseMediaName(String fileName) {
  var name = fileName;
  final dot = name.lastIndexOf('.');
  if (dot > 0) name = name.substring(0, dot);
  final cleaned = name
      .replaceAll(RegExp(r'[._]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final versionParts = <String>[];
  for (final part in cleaned.split(' ')) {
    final lower = part.toLowerCase();
    if (RegExp(
      r'^(2160p|1080p|720p|480p|4k|uhd|bluray|blu-ray|webrip|web-dl|webdl|hdtv|remux|hdr|dv|x264|x265|h264|h265|hevc|av1|aac|dts|atmos|proper|repack)$',
    ).hasMatch(lower)) {
      versionParts.add(part);
    }
  }
  final episodeMatch = RegExp(r'[Ss](\d{1,2})\s*[Ee](\d{1,3})')
      .firstMatch(cleaned);
  final crossMatch = episodeMatch == null
      ? RegExp(r'\b(\d{1,2})x(\d{1,3})\b').firstMatch(cleaned)
      : null;
  final season = int.tryParse(episodeMatch?[1] ?? crossMatch?[1] ?? '') ?? 0;
  final episode = int.tryParse(episodeMatch?[2] ?? crossMatch?[2] ?? '') ?? 0;

  var titlePart = cleaned;
  if (episodeMatch != null) {
    titlePart = cleaned.substring(0, episodeMatch.start);
  } else if (crossMatch != null) {
    titlePart = cleaned.substring(0, crossMatch.start);
  }
  final yearMatches = RegExp(r'(19|20)\d{2}').allMatches(titlePart);
  final year = yearMatches.isEmpty
      ? 0
      : int.tryParse(yearMatches.last[0]!) ?? 0;
  var title = titlePart;
  if (year > 0) {
    title = title.replaceFirst(RegExp('\\b$year\\b'), ' ');
  }
  for (final part in versionParts) {
    title = title.replaceAll(RegExp('\\b${RegExp.escape(part)}\\b'), ' ');
  }
  title = title.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (title.isEmpty) title = cleaned;
  return (
    title: title,
    year: year,
    season: season,
    episode: episode,
    versionLabel: versionParts.join(' '),
  );
}

bool isLocalVideoName(String name) => RegExp(
  r'\.(mp4|m4v|mkv|avi|mov|webm|ts|m2ts|flv|rmvb|wmv|mpg|mpeg|iso)$',
  caseSensitive: false,
).hasMatch(name.trim());

String _stableId(String prefix, String input) {
  // 32 位 FNV-1a：Web 与 VM 得到同一结果，库身份可跨平台保持。
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return '$prefix${hash.toRadixString(16).padLeft(8, '0')}';
}

/// 规范相对路径：反斜杠转正斜杠、拒绝绝对路径与 `..` 越界。
String? normalizeRelativePath(String raw) {
  final value = raw.trim().replaceAll('\\', '/');
  if (value.isEmpty || value.startsWith('/')) return null;
  if (RegExp(r'^[A-Za-z]:').hasMatch(value)) return null;
  final parts = value.split('/');
  if (parts.any((part) => part == '..')) return null;
  return parts.where((part) => part.isNotEmpty).join('/');
}

String _joinPath(MediaScanSource source, String relative) {
  final root = source.rootPath.trim();
  if (root.isEmpty) return relative.replaceAll('\\', '/');
  final separator = root.endsWith('/') || root.endsWith('\\') ? '' : '/';
  return '$root$separator${relative.replaceAll('\\', '/')}';
}

LocalMediaEntry _buildEntry({
  required String libraryId,
  required MediaScanSource source,
  required MediaFileCandidate candidate,
  required String relativePath,
}) {
  final parsed = parseMediaName(candidate.name);
  final hasNfoTitle = candidate.nfoTitle.trim().isNotEmpty;
  final title = hasNfoTitle ? candidate.nfoTitle.trim() : parsed.title;
  final year = candidate.nfoYear > 0 ? candidate.nfoYear : parsed.year;
  final season = candidate.nfoSeason > 0 ? candidate.nfoSeason : parsed.season;
  final episode = candidate.nfoEpisode > 0
      ? candidate.nfoEpisode
      : parsed.episode;
  final fileKey = buildFileKey(
    rootKey: candidate.rootKey,
    relativePath: relativePath,
  );
  final versionLabel = parsed.versionLabel.isEmpty
      ? relativePath.split('/').last
      : parsed.versionLabel;
  return LocalMediaEntry(
    resourceRef: buildResourceRef(fileKey),
    fileKey: fileKey,
    rootKey: candidate.rootKey,
    rootLabel: source.rootLabel,
    relativePath: relativePath,
    path: _joinPath(source, relativePath),
    title: title,
    versionLabel: versionLabel,
    workId: buildMediaWorkId(libraryId: libraryId, title: title, year: year),
    versionId: buildVersionId(fileKey),
    year: year,
    season: season,
    episode: episode,
    episodeToken: buildEpisodeToken(season, episode),
    size: candidate.size,
    modifiedMs: candidate.modifiedMs,
    subtitlePath: candidate.subtitlePath,
    nfoPath: candidate.nfoPath,
    posterPath: candidate.posterPath,
    titleFromNfo: hasNfoTitle,
  );
}
