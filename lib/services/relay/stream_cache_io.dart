import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 播放中继的磁盘缓存。
///
/// 「边播边缓存」把播放器已经下行的分片顺手写到本地：重新拖回看过的位置、
/// 或者第二天重看同一集时，直接读盘不再回源。
///
/// 只缓存**整段 GET 的小文件**（HLS 分片、封面图之类）：
/// 带 Range 的请求、m3u8 清单、gzip 响应、以及超过 [maxEntryBytes] 的响应
/// 都不进缓存 —— 大文件交给播放器自己的内存缓冲，免得一轮播放就把盘塞满。
///
/// MISA-05-01 起增加：
/// - 完整性与校验信息（长度 + SHA-256 + complete/persistable 标记）；
/// - 保留（retained）与固定（pinned）：保留项/固定项不被 LRU 淘汰、不被清缓存；
/// - 配额压缩返回实际回收字节；
/// - 仅完整、可保留、校验通过的缓存可转为离线副本；
/// - 清缓存只删除已知缓存条目，不触碰 downloads/、外部原片、保留/固定项。
class StreamDiskCache {
  StreamDiskCache({
    required this.dir,
    required this.enabled,
    required this.limitMb,
  });

  /// 缓存根目录（`<应用数据>/cache/stream`）。
  final String dir;

  /// 是否启用；由设置页的开关实时决定，不重启也能生效。
  final bool Function() enabled;

  /// 容量上限（MB），超出按「最久未使用」淘汰。
  final int Function() limitMb;

  /// 单条上限：分片一般 2–8MB，超过 64MB 的多半是整片 MP4，不缓存。
  static const int maxEntryBytes = 64 * 1024 * 1024;

  final Map<String, int> _sizes = {};

  /// 最近一次命中的时间：淘汰按它排序，避免每次都 stat 整个目录。
  final Map<String, DateTime> _touched = {};

  /// 条目 Content-Type：命中是高频路径，首次读 `.json` 后缓存在内存里，
  /// 后续不再为每个分片多做两次磁盘 IO。
  final Map<String, String> _types = {};

  /// 条目 SHA-256 缓存（首次读 `.json` 后缓存）。
  final Map<String, String> _sha = {};

  /// 已经确认存在的分片目录，避免每个分片都 create 一次。
  final Set<String> _readyDirs = {};

  /// 用户保留项（持久化到条目的 `.json` 元数据，重启后仍保留）。
  final Set<String> _retained = <String>{};

  /// 当前正在播放/占用的固定项（仅内存，播放结束后解除）。
  final Set<String> _pinned = <String>{};

  int _bytes = 0;
  bool _indexed = false;
  String _indexedDir = '';

  /// 正在后台构建的索引；`null` = 没有进行中的扫描。
  Future<void>? _indexing;

  /// 缓存键：地址的 sha1。分片地址通常自带签名、随清单变化，直接哈希即可。
  static String keyOf(String url) => sha1.convert(utf8.encode(url)).toString();

  static String _sep() => Platform.pathSeparator;

  bool _insideDir(String path) {
    final root = p.normalize(p.absolute(dir));
    final target = p.normalize(p.absolute(path));
    if (root.isEmpty || target.isEmpty) return false;
    final r = Platform.isWindows ? root.toLowerCase() : root;
    final t = Platform.isWindows ? target.toLowerCase() : target;
    if (r == t) return true;
    final sep = Platform.isWindows ? Platform.pathSeparator : '/';
    final prefix = r.endsWith(sep) ? r : '$r$sep';
    return t.startsWith(prefix);
  }

  /// 只把受控缓存目录内、非链接/目录联接的真实普通文件视为可操作条目。
  Future<bool> _isSafeRegularFile(String path) async {
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.file) return false;
      if (!_insideDir(path)) return false;
      final real = await File(path).resolveSymbolicLinks();
      if (!_insideDir(real)) return false;
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _isCacheTmpName(String name) =>
      RegExp(r'^[0-9a-f]{40}\.tmp$').hasMatch(name);

  bool _isCacheEntryLayout(String path) {
    final name = _keyOfPath(path);
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(name)) return false;
    final parent = File(path).parent.path;
    final sepIndex = parent.lastIndexOf(_sep());
    final parentName = sepIndex >= 0 ? parent.substring(sepIndex + 1) : parent;
    return parentName == name.substring(0, 2);
  }

  bool _isCacheTmpLayout(String path) {
    final name = _keyOfPath(path);
    if (!_isCacheTmpName(name)) return false;
    final parent = File(path).parent.path;
    final sepIndex = parent.lastIndexOf(_sep());
    final parentName = sepIndex >= 0 ? parent.substring(sepIndex + 1) : parent;
    return parentName == name.substring(0, 2);
  }

  static bool isConvertibleContentType(String contentType) {
    final value = contentType.toLowerCase().split(';').first.trim();
    if (value.isEmpty) return false;
    if (value.startsWith('image/') || value.startsWith('audio/')) return false;
    if (value.contains('mpegurl') || value.contains('mp2t')) return false;
    if (value.contains('octet-stream')) return false;
    return value == 'video/mp4' ||
        value == 'video/x-matroska' ||
        value == 'video/quicktime' ||
        value == 'video/webm' ||
        value == 'video/x-msvideo' ||
        value == 'video/x-flv' ||
        value == 'video/mpeg' ||
        value == 'video/x-m4v';
  }

  File _entry(String key) {
    final shard = key.length >= 2 ? key.substring(0, 2) : '00';
    return File('$dir${_sep()}$shard${_sep()}$key');
  }

  String _pathOfKey(String key) => _entry(key).path;

  String _keyOfPath(String path) {
    final index = path.lastIndexOf(_sep());
    return index >= 0 ? path.substring(index + 1) : path;
  }

  bool _isProtectedPath(String path) {
    final key = _keyOfPath(path);
    return _pinned.contains(key) || _retained.contains(key);
  }

  /// `downloads/` 是播放器「下载视频」的落盘目录：它和缓存共用同一个根路径，
  /// 但不参与 LRU 淘汰，也不会被「清空播放缓存」删掉。
  String get _downloadsDir => '$dir${_sep()}downloads';
  String get _downloadsPrefix => '$_downloadsDir${_sep()}';

  File _meta(String key) => File('${_entry(key).path}.json');

  /// 后台预热索引：应用启动后就把目录扫完，首个分片不必再等这次扫描。
  ///
  /// 扫描期间的请求不再阻塞等待（见 [open]），最多是暂时不参与淘汰。
  void warmUp() {
    if (dir.isEmpty || _indexed) return;
    unawaited(_ensureIndex());
  }

  Future<void> _ensureIndex() {
    if (dir.isEmpty || (_indexed && _indexedDir == dir)) {
      return Future<void>.value();
    }
    final pending = _indexing;
    if (pending != null) return pending;
    final task = _buildIndex();
    _indexing = task;
    return task;
  }

  Future<void> _buildIndex() async {
    try {
      _sizes.clear();
      _touched.clear();
      _types.clear();
      _sha.clear();
      _retained.clear();
      _bytes = 0;
      _indexedDir = dir;
      final root = Directory(dir);
      if (!await root.exists()) {
        _indexed = true;
        return;
      }
      // 不跟随目录链接/目录联接：避免把缓存根外的文件当成条目或误删。
      await for (final entity in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is! File) continue;
        final path = entity.path;
        if (!_insideDir(path)) continue;
        // 下载目录与缓存共用根路径，但不能被当成缓存条目索引 / 淘汰。
        if (path.startsWith(_downloadsPrefix)) continue;
        final name = _keyOfPath(path);
        if (name.endsWith('.tmp')) {
          // 上次进程被杀留下的半截文件：只清理符合缓存分片命名的 `.tmp`，
          // 不触碰外部文件、链接或目录。
          if (_isCacheTmpLayout(path) && await _isSafeRegularFile(path)) {
            try {
              final stat = await entity.stat();
              await entity.delete();
              _bytes = _bytes;
              // 不把临时文件计入占用，直接清理。
              if (stat.size < 0) continue;
            } catch (_) {}
          }
          continue;
        }
        if (path.endsWith('.json')) continue;
        // 只把 `<两位分片>/<40 位 sha1>` 结构的普通文件当作缓存条目；
        // 其他文件（例如外部原片）不属于缓存，清缓存/淘汰都不会动它。
        if (!_isCacheEntryLayout(path)) continue;
        if (!await _isSafeRegularFile(path)) continue;
        // 扫描期间可能已经有新分片落盘：不要重复计入。
        if (_sizes.containsKey(path)) continue;
        try {
          final stat = await entity.stat();
          if (stat.size <= 0) continue;
          _sizes[path] = stat.size;
          _touched[path] = _touched[path] ?? stat.modified;
          _bytes += stat.size;
          final key = _keyOfPath(path);
          final meta = await _readMetaMap(key);
          final type = meta['type'];
          if (type is String && type.trim().isNotEmpty) {
            _types[path] = type.trim();
          }
          if (meta['retained'] == true) _retained.add(key);
        } catch (_) {}
      }
      _indexed = true;
    } catch (_) {
      // 目录不可读时保留已扫到的部分；标记为已索引，避免每个分片都重扫一遍。
      _indexed = true;
    } finally {
      _indexing = null;
    }
  }

  /// 命中则返回可读条目，并把 mtime 刷新（LRU 不误删仍在用的分片）。
  Future<StreamCacheEntry?> lookup(String key) async {
    if (dir.isEmpty || !enabled()) return null;
    final file = _entry(key);
    try {
      // 直接 stat：存在 + 大小一次拿到，失败即未命中。
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      if (stat.size <= 0) {
        _drop(file.path);
        return null;
      }
      var contentType = _types[file.path];
      var sha = _sha[file.path];
      if (contentType == null || sha == null) {
        final meta = await _readMetaMap(key);
        final type = meta['type'];
        if (type is String && type.trim().isNotEmpty) {
          contentType = type.trim();
          _types[file.path] = contentType;
        } else {
          contentType ??= 'application/octet-stream';
        }
        sha = (meta['sha256'] ?? '').toString();
        _sha[file.path] = sha;
        if (meta['retained'] == true) {
          _retained.add(key);
        } else {
          _retained.remove(key);
        }
      }
      // 只更新内存里的访问时间：命中是高频路径，不该每次都写盘。
      _touched[file.path] = DateTime.now();
      return StreamCacheEntry(
        file: file,
        contentType: contentType,
        length: stat.size,
        sha256: sha,
        retained: _retained.contains(key),
      );
    } catch (_) {
      return null;
    }
  }

  /// 旧版本把转离线的目标路径写进 `owner` 字段，同时该字段又用于成员归属。
  /// 路径样式的值不能视为成员 id；迁移时挪到独立的 [localCopy] 引用，并把
  /// 归属标为无法确认（保守处理：不向其他成人展示、不参与按成员清理）。
  static bool _looksLikePathValue(String value) {
    final v = value.trim();
    if (v.isEmpty) return false;
    if (v.contains('/') || v.contains('\\')) return true;
    return RegExp(r'^[A-Za-z]:').hasMatch(v);
  }

  static Map<String, dynamic> _normalizeMeta(Map<String, dynamic> raw) {
    final meta = Map<String, dynamic>.from(raw);
    var owner = (meta['owner'] ?? '').toString().trim();
    var localCopy = (meta['localCopy'] ?? '').toString().trim();
    var uncertain = meta['ownerUncertain'] == true;
    if (owner.isNotEmpty && _looksLikePathValue(owner)) {
      if (localCopy.isEmpty) localCopy = owner;
      owner = '';
      uncertain = true;
    }
    if (uncertain) owner = '';
    meta['owner'] = owner;
    if (localCopy.isNotEmpty) {
      meta['localCopy'] = localCopy;
    } else {
      meta.remove('localCopy');
    }
    if (uncertain) {
      meta['ownerUncertain'] = true;
    } else {
      meta.remove('ownerUncertain');
    }
    return meta;
  }

  Future<Map<String, dynamic>> _readMetaRaw(String key) async {
    try {
      final decoded = jsonDecode(await _meta(key).readAsString());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<Map<String, dynamic>> _readMetaMap(String key) async {
    final raw = await _readMetaRaw(key);
    if (raw.isEmpty) return raw;
    return _normalizeMeta(raw);
  }

  Future<bool> _writeMetaMap(String key, Map<String, dynamic> meta) async {
    try {
      await _meta(key).writeAsString(jsonEncode(_normalizeMeta(meta)));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 未命中时开一个写入口；返回 null 表示这次响应不进缓存。
  ///
  /// [persistable] = false 表示直播、受限流或临时会话：可以临时缓存播放，
  /// 但不可转为离线副本（原因写入元数据 [notPersistableReason]）。
  Future<StreamCacheWriter?> open(
    String key, {
    required String contentType,
    required int length,
    bool persistable = false,
    String notPersistableReason = '',
    bool wholeResource = false,
    String owner = '',
  }) async {
    if (dir.isEmpty || !enabled()) return null;
    if (length <= 0 || length > maxEntryBytes) return null;
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(key)) return null;
    if (_indexed) {
      // 索引已就绪：淘汰只动内存记账，文件删除异步进行，不占取流路径。
      // 其他实例可能刚修改了保留标记，淘汰前先刷新，避免误删保留项。
      await refreshRetention();
      _evictFor(length);
    } else {
      // 首次启用 / 刚启动：后台补索引，本次分片先照常落盘。
      // 若在这里 await 整目录扫描，首片会被拖住几百毫秒到数秒。
      unawaited(_ensureIndex());
    }
    final entry = _entry(key);
    try {
      final parent = entry.parent;
      if (!_readyDirs.contains(parent.path)) {
        await parent.create(recursive: true);
        _readyDirs.add(parent.path);
      }
      final tmp = File('${entry.path}.tmp');
      if (await tmp.exists()) await tmp.delete();
      return StreamCacheWriter._(
        cache: this,
        key: key,
        entry: entry,
        tmp: tmp,
        sink: tmp.openWrite(),
        contentType: contentType,
        expectedLength: length,
        persistable: persistable,
        notPersistableReason: notPersistableReason,
        wholeResource: wholeResource,
        owner: owner,
      );
    } catch (_) {
      return null;
    }
  }

  void _evictFor(int incoming) {
    final limit = limitMb() * 1024 * 1024;
    if (limit <= 0 || _bytes + incoming <= limit) return;
    // 按内存里记录的访问时间排序，不再逐个 stat 文件 —— 这一步在每个分片
    // 落盘前都会跑，全量磁盘 IO 会把边播缓存本身变成新的卡顿源。
    final paths = _sizes.keys.where((path) => !_isProtectedPath(path)).toList()
      ..sort((a, b) {
        final ta = _touched[a];
        final tb = _touched[b];
        if (ta == null && tb == null) return 0;
        if (ta == null) return -1;
        if (tb == null) return 1;
        return ta.compareTo(tb);
      });
    for (final path in paths) {
      if (_bytes + incoming <= limit) break;
      _drop(path);
    }
  }

  /// 从索引里移除一条：记账同步完成，删文件异步进行。
  /// 固定/保留项不会被淘汰（保护由调用方过滤，这里再兜底一次）。
  void _drop(String path) {
    if (_isProtectedPath(path)) return;
    _removeFromIndex(path);
    unawaited(_deleteEntry(File(path)));
  }

  void _removeFromIndex(String path) {
    final size = _sizes.remove(path);
    _touched.remove(path);
    _types.remove(path);
    _sha.remove(path);
    if (size != null) _bytes -= size;
    if (_bytes < 0) _bytes = 0;
  }

  Future<int> _deleteEntry(File file) async {
    var reclaimed = 0;
    if (!await _isSafeRegularFile(file.path)) return 0;
    try {
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file) {
        await file.delete();
        reclaimed += stat.size;
      }
    } catch (_) {}
    try {
      final metaPath = '${file.path}.json';
      final meta = File(metaPath);
      final type = await FileSystemEntity.type(metaPath, followLinks: false);
      if (type == FileSystemEntityType.file && _insideDir(metaPath)) {
        await meta.delete();
      }
    } catch (_) {}
    return reclaimed;
  }

  void _put(String path, int length, String contentType) {
    final old = _sizes[path];
    if (old != null) _bytes -= old;
    _sizes[path] = length;
    _touched[path] = DateTime.now();
    _types[path] = contentType;
    _bytes += length;
  }

  /// 固定条目（正在播放/占用），避免被 LRU 淘汰或清缓存误删。
  void pinKey(String key) {
    if (key.trim().isEmpty) return;
    _pinned.add(key);
  }

  void unpinKey(String key) {
    _pinned.remove(key);
  }

  bool isPinned(String key) => _pinned.contains(key);

  /// 用户保留该缓存条目（持久化到元数据，重启后仍保留）。
  ///
  /// [owner] 是成员归属（成员 id），只在条目尚未归属时写入；不能把本地路径
  /// 当作归属，也不能抢占其他成员已归属的条目。保留状态、成员归属与
  /// [localCopy] 本地副本引用分别保存。
  Future<bool> retainKey(String key, {String owner = ''}) async {
    await _ensureIndex();
    final path = _pathOfKey(key);
    if (!_sizes.containsKey(path)) return false;
    if (!await _isSafeRegularFile(path)) return false;
    final meta = await _readMetaMap(key);
    if (meta['ownerUncertain'] == true) return false;
    final requested = owner.trim();
    if (requested.isNotEmpty) {
      if (_looksLikePathValue(requested)) return false;
      final existing = (meta['owner'] ?? '').toString().trim();
      if (existing.isNotEmpty && existing != requested) return false;
      meta['owner'] = requested;
    }
    meta['retained'] = true;
    final ok = await _writeMetaMap(key, meta);
    if (!ok) return false;
    _retained.add(key);
    return true;
  }

  /// 取消保留（仅影响之后的自动清理/清缓存，不会立即删文件）。
  /// 仅清除保留状态，保留成员归属与本地副本引用，避免取消保留后条目
  /// 变成“无主共享”而被其他成员看到或清理。
  Future<bool> releaseKey(
    String key, {
    String actingMemberId = '',
    bool isChild = false,
  }) async {
    await _ensureIndex();
    final path = _pathOfKey(key);
    if (!_sizes.containsKey(path)) return false;
    final meta = await _readMetaMap(key);
    if (meta['ownerUncertain'] == true) return false;
    final owner = (meta['owner'] ?? '').toString().trim();
    final actor = actingMemberId.trim();
    if (isChild && (actor.isEmpty || owner != actor)) return false;
    if (actor.isNotEmpty && owner.isNotEmpty && owner != actor) return false;
    if (isChild && owner.isEmpty) return false;
    meta['retained'] = false;
    final ok = await _writeMetaMap(key, meta);
    if (!ok) return false;
    _retained.remove(key);
    return true;
  }

  bool isRetained(String key) => _retained.contains(key);

  Set<String> get retainedKeys => Set<String>.unmodifiable(_retained);

  /// 从磁盘元数据刷新保留集合：中继、下载页、设置页与后台淘汰即使各自
  /// 持有实例，也以持久化元数据为准，避免内存保留集合不同步。
  Future<void> refreshRetention() async {
    await _ensureIndex();
    final retained = <String>{};
    for (final path in _sizes.keys.toList()) {
      final key = _keyOfPath(path);
      try {
        final meta = await _readMetaMap(key);
        if (meta['retained'] == true) {
          retained.add(key);
        } else {
          final cachedType = _types[path];
          if (cachedType != null) {
            // 元数据存在但未保留：清掉旧的保留标记。
          }
        }
      } catch (_) {}
    }
    _retained
      ..clear()
      ..addAll(retained);
  }

  /// 删除单个缓存条目；保留项/固定项默认拒绝。返回实际回收字节。
  /// [actingMemberId]/[isChild] 用于页面复核：儿童只能删自己条目，
  /// 成员不能删其他成员条目，归属无法确认的旧条目不由单条删除处理。
  Future<int> removeEntry(
    String key, {
    bool allowRetained = false,
    String actingMemberId = '',
    bool isChild = false,
  }) async {
    await _ensureIndex();
    await refreshRetention();
    final path = _pathOfKey(key);
    if (!_sizes.containsKey(path)) return 0;
    if (_pinned.contains(key)) return 0;
    if (_retained.contains(key) && !allowRetained) return 0;
    final meta = await _readMetaMap(key);
    if (meta['ownerUncertain'] == true) return 0;
    final owner = (meta['owner'] ?? '').toString().trim();
    final actor = actingMemberId.trim();
    if (isChild && (actor.isEmpty || owner != actor)) return 0;
    if (actor.isNotEmpty && owner.isNotEmpty && owner != actor) return 0;
    if (actor.isNotEmpty && isChild && owner.isEmpty) return 0;
    final reclaimed = await _deleteEntry(File(path));
    if (reclaimed <= 0 && await _isSafeRegularFile(path)) return 0;
    _removeFromIndex(path);
    if (allowRetained) {
      _retained.remove(key);
      try {
        await _meta(key).delete();
      } catch (_) {}
    }
    return reclaimed;
  }

  StreamCacheEntryInfo _buildEntryInfo(
    String path,
    int size,
    Map<String, dynamic> meta,
  ) {
    final key = _keyOfPath(path);
    final sha = (meta['sha256'] ?? '').toString();
    final length = meta['length'];
    final complete = meta['complete'] == true;
    final persistable = meta['persistable'] == true;
    final wholeResource = meta['wholeResource'] == true;
    final reason = (meta['reason'] ?? '').toString();
    final retained = _retained.contains(key) || meta['retained'] == true;
    final uncertain = meta['ownerUncertain'] == true;
    final owner = uncertain ? '' : (meta['owner'] ?? '').toString().trim();
    final localCopy = (meta['localCopy'] ?? '').toString().trim();
    final contentType =
        _types[path] ??
        (meta['type'] is String
            ? (meta['type'] as String).trim()
            : 'application/octet-stream');
    final typeOk = isConvertibleContentType(contentType);
    final convertible =
        complete &&
        persistable &&
        wholeResource &&
        length is int &&
        length == size &&
        sha.isNotEmpty &&
        typeOk &&
        !uncertain;
    String notConvertibleReason = '';
    if (!convertible) {
      if (uncertain) {
        notConvertibleReason = '条目归属无法确认（旧版本路径归属记录），不能转为离线副本';
      } else if (!complete || length is! int || length != size || sha.isEmpty) {
        notConvertibleReason = '缓存条目不完整或缺少校验信息';
      } else if (!persistable) {
        notConvertibleReason = reason.isNotEmpty
            ? reason
            : '未声明为完整可保留资源（分片、图片、音频或受限流不可转离线）';
      } else if (!wholeResource) {
        notConvertibleReason = '仅完整视频资源可转离线（首片/分片不可转整集）';
      } else if (!typeOk) {
        notConvertibleReason = '封装类型不支持转为离线影片';
      }
    }
    return StreamCacheEntryInfo(
      key: key,
      filePath: path,
      sizeBytes: size,
      contentType: contentType,
      sha256: sha,
      complete: complete,
      persistable: persistable,
      notPersistableReason: reason,
      retained: retained,
      pinned: _pinned.contains(key),
      convertible: convertible,
      wholeResource: wholeResource,
      owner: owner,
      ownerUncertain: uncertain,
      localCopy: localCopy,
      notConvertibleReason: notConvertibleReason,
    );
  }

  Future<StreamCacheEntryInfo?> _infoForKey(String key) async {
    final path = _pathOfKey(key);
    final size = _sizes[path];
    if (size == null) return null;
    final meta = await _readMetaMap(key);
    return _buildEntryInfo(path, size, meta);
  }

  /// 条目列表（管理页展示：来源、占用、是否可转离线）。
  Future<List<StreamCacheEntryInfo>> entries() async {
    await _ensureIndex();
    await refreshRetention();
    final out = <StreamCacheEntryInfo>[];
    for (final entry in _sizes.entries) {
      final meta = await _readMetaMap(_keyOfPath(entry.key));
      out.add(_buildEntryInfo(entry.key, entry.value, meta));
    }
    out.sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));
    return out;
  }

  /// 迁移旧元数据：把误写进 `owner` 的本地路径挪到 `localCopy`，归属标为
  /// 无法确认；空归属保持共享（旧版本未区分成员）；返回统计供证据使用。
  Future<Map<String, int>> migrateLegacyMetadata() async {
    await _ensureIndex();
    var emptyOwner = 0;
    var pathOwner = 0;
    var uncertain = 0;
    var rewritten = 0;
    for (final path in _sizes.keys.toList()) {
      final key = _keyOfPath(path);
      final raw = await _readMetaRaw(key);
      if (raw.isEmpty) continue;
      final rawOwner = (raw['owner'] ?? '').toString().trim();
      if (rawOwner.isEmpty) emptyOwner++;
      if (_looksLikePathValue(rawOwner)) pathOwner++;
      final normalized = _normalizeMeta(raw);
      if (normalized['ownerUncertain'] == true) uncertain++;
      if (jsonEncode(raw) != jsonEncode(normalized)) {
        if (await _writeMetaMap(key, normalized)) rewritten++;
      }
    }
    return <String, int>{
      'entries': _sizes.length,
      'emptyOwner': emptyOwner,
      'pathOwner': pathOwner,
      'uncertain': uncertain,
      'rewritten': rewritten,
    };
  }

  /// 仅完整、可保留且校验通过的缓存条目可转为离线副本。
  ///
  /// 复制到 [targetPath]（先写同目录唯一临时 `.part`，校验 SHA-256 后再
  /// 改名为目标文件），成功后保留原缓存、记录本地副本引用 [localCopy]，
  /// 不覆盖任何已存在的目标文件（被抢占即失败并清理临时文件）。
  /// [memberId] 非空时用于归属复核/认领：不能转换其他成员条目，共享条目
  /// 转换后归属该成员。
  Future<CacheOfflineConversion> convertToOffline({
    required String key,
    required String targetPath,
    String memberId = '',
  }) async {
    await _ensureIndex();
    final path = _pathOfKey(key);
    final size = _sizes[path];
    if (size == null || size <= 0) {
      return const CacheOfflineConversion.failed('missing', '缓存条目不存在');
    }
    if (!await _isSafeRegularFile(path)) {
      return const CacheOfflineConversion.failed(
        'unsafe',
        '缓存条目不在受控目录内或是链接，拒绝转换',
      );
    }
    final meta = await _readMetaMap(key);
    if (meta['ownerUncertain'] == true) {
      return const CacheOfflineConversion.failed(
        'ownerUncertain',
        '条目归属无法确认，不能转为离线副本',
      );
    }
    final member = memberId.trim();
    if (member.isNotEmpty && _looksLikePathValue(member)) {
      return const CacheOfflineConversion.failed('invalidMember', '成员标识无效');
    }
    final owner = (meta['owner'] ?? '').toString().trim();
    if (member.isNotEmpty && owner.isNotEmpty && owner != member) {
      return const CacheOfflineConversion.failed(
        'ownerMismatch',
        '缓存条目不归属于当前档案，不能转为离线副本',
      );
    }
    final sha = (meta['sha256'] ?? '').toString();
    final length = meta['length'];
    final complete = meta['complete'] == true;
    if (!complete || length is! int || length != size || sha.isEmpty) {
      return const CacheOfflineConversion.failed(
        'unverified',
        '缓存条目不完整或缺少校验信息，不能转为离线副本',
      );
    }
    if (meta['persistable'] != true) {
      final reason = (meta['reason'] ?? '').toString().trim();
      return CacheOfflineConversion.failed(
        'notPersistable',
        reason.isNotEmpty ? reason : '该缓存未声明为完整可保留资源（分片、图片、音频或受限流不可转离线）',
      );
    }
    if (meta['wholeResource'] != true) {
      return const CacheOfflineConversion.failed(
        'notWholeResource',
        '仅完整视频资源可转离线（首片/分片不可转整集）',
      );
    }
    final contentType =
        (meta['type'] ?? _types[path] ?? 'application/octet-stream').toString();
    if (!isConvertibleContentType(contentType)) {
      return const CacheOfflineConversion.failed(
        'unsupportedContainer',
        '封装类型不支持转为离线影片（图片、音频、清单或未知类型不可转换）',
      );
    }
    final target = File(targetPath);
    if (await target.exists()) {
      return const CacheOfflineConversion.failed(
        'targetExists',
        '目标文件已存在，拒绝覆盖',
      );
    }
    final tmpPath =
        '$targetPath.$pid.${DateTime.now().microsecondsSinceEpoch}.part';
    final tmp = File(tmpPath);
    try {
      final parent = target.parent;
      if (!await parent.exists()) await parent.create(recursive: true);
      final sink = tmp.openWrite();
      await sink.addStream(File(path).openRead());
      await sink.close();
      final copiedSha = (await sha256.bind(tmp.openRead()).first).toString();
      if (copiedSha != sha) {
        try {
          await tmp.delete();
        } catch (_) {}
        return const CacheOfflineConversion.failed(
          'verifyFailed',
          '离线副本校验未通过，已丢弃',
        );
      }
      // 目标文件在复制期间被抢占：绝不覆盖，清理临时文件后失败返回。
      if (await target.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
        return const CacheOfflineConversion.failed(
          'targetExists',
          '目标文件已存在，拒绝覆盖',
        );
      }
      try {
        await tmp.rename(targetPath);
      } catch (_) {
        if (await target.exists()) {
          try {
            await tmp.delete();
          } catch (_) {}
          return const CacheOfflineConversion.failed(
            'targetExists',
            '目标文件已存在，拒绝覆盖',
          );
        }
        rethrow;
      }
      final nextMeta = Map<String, dynamic>.from(meta);
      nextMeta['retained'] = true;
      nextMeta['localCopy'] = targetPath;
      if (member.isNotEmpty &&
          (nextMeta['owner'] ?? '').toString().trim().isEmpty) {
        nextMeta['owner'] = member;
      }
      final marked = await _writeMetaMap(key, nextMeta);
      if (!marked) {
        // 元数据写入失败：回滚本次刚创建的目标文件，避免留下无记录副本。
        try {
          if (await target.exists()) await target.delete();
        } catch (_) {}
        return const CacheOfflineConversion.failed(
          'metaFailed',
          '写入缓存元数据失败，已回滚离线副本',
        );
      }
      _retained.add(key);
      return CacheOfflineConversion(
        ok: true,
        bytes: size,
        sha256: sha,
        failure: '',
        message: '',
      );
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return const CacheOfflineConversion.failed('ioFailed', '写入离线副本失败');
    }
  }

  /// 按配额压缩缓存：只淘汰未固定/未保留的条目，返回实际回收字节。
  Future<CacheCompactionResult> compressToQuota({
    int? quotaMb,
    bool includeRetained = false,
  }) async {
    if (dir.isEmpty) {
      return const CacheCompactionResult(
        reclaimedBytes: 0,
        evictedEntries: 0,
        remainingBytes: 0,
        limitBytes: 0,
      );
    }
    await _ensureIndex();
    await refreshRetention();
    final limit = (quotaMb ?? limitMb()) * 1024 * 1024;
    var reclaimed = 0;
    var evicted = 0;
    if (limit <= 0) {
      return CacheCompactionResult(
        reclaimedBytes: 0,
        evictedEntries: 0,
        remainingBytes: _bytes,
        limitBytes: 0,
      );
    }
    final candidates =
        _sizes.keys.where((path) {
          final key = _keyOfPath(path);
          if (_pinned.contains(key)) return false;
          if (_retained.contains(key) && !includeRetained) return false;
          return true;
        }).toList()..sort((a, b) {
          final ta = _touched[a];
          final tb = _touched[b];
          if (ta == null && tb == null) return 0;
          if (ta == null) return -1;
          if (tb == null) return 1;
          return ta.compareTo(tb);
        });
    for (final path in candidates) {
      if (_bytes <= limit) break;
      final key = _keyOfPath(path);
      final bytes = await _deleteEntry(File(path));
      _removeFromIndex(path);
      if (_retained.contains(key) && includeRetained) _retained.remove(key);
      reclaimed += bytes;
      evicted++;
    }
    return CacheCompactionResult(
      reclaimedBytes: reclaimed,
      evictedEntries: evicted,
      remainingBytes: _bytes,
      limitBytes: limit,
    );
  }

  /// 清空缓存（设置页的「清空缓存」）。保留下载视频目录、保留项、固定项
  /// 以及任何不属于缓存条目的外部文件。返回实际回收字节。
  Future<int> clearWithResult({bool includeRetained = false}) async {
    if (dir.isEmpty) return 0;
    await _ensureIndex();
    await refreshRetention();
    var reclaimed = 0;
    final targets = <String>[];
    for (final path in _sizes.keys) {
      final key = _keyOfPath(path);
      if (_pinned.contains(key)) continue;
      if (_retained.contains(key) && !includeRetained) continue;
      targets.add(path);
    }
    for (final path in targets) {
      final key = _keyOfPath(path);
      reclaimed += await _deleteEntry(File(path));
      _removeFromIndex(path);
      if (includeRetained) _retained.remove(key);
    }
    // 清理上次遗留的半截 `.tmp`（仅缓存分片临时文件，不触碰 downloads/，
    // 不跟随链接，只删受控目录内的普通文件）。
    try {
      final root = Directory(dir);
      if (await root.exists()) {
        await for (final entity in root.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is! File) continue;
          if (entity.path.startsWith(_downloadsPrefix)) continue;
          if (!_insideDir(entity.path)) continue;
          if (!_isCacheTmpLayout(entity.path)) continue;
          if (!await _isSafeRegularFile(entity.path)) continue;
          try {
            final stat = await entity.stat();
            await entity.delete();
            reclaimed += stat.size;
          } catch (_) {}
        }
      }
    } catch (_) {}
    return reclaimed;
  }

  // ---------------------------------------------------------------------------
  // 按成员范围清理 / 压缩 与 设备级空间管理
  // ---------------------------------------------------------------------------

  Future<CacheScopeItemOutcome> _scopedDelete(
    String key, {
    required String memberId,
    required bool deviceLevel,
    required bool includeRetained,
    required bool includeUncertain,
    required CacheScopeExpectation? expectation,
    bool requireExpectation = false,
  }) async {
    final fresh = await _infoForKey(key);
    if (fresh == null) {
      return CacheScopeItemOutcome(
        key: key,
        owner: '',
        sizeBytes: 0,
        deleted: false,
        reclaimedBytes: 0,
        reason: 'missing',
      );
    }
    CacheScopeItemOutcome skip(String reason) => CacheScopeItemOutcome(
      key: key,
      owner: fresh.owner,
      sizeBytes: fresh.sizeBytes,
      deleted: false,
      reclaimedBytes: 0,
      reason: reason,
    );
    if (fresh.pinned) return skip('pinned');
    if (fresh.retained && !includeRetained) return skip('retained');
    if (fresh.ownerUncertain && !includeUncertain) {
      return skip('ownerUncertain');
    }
    if (expectation == null && requireExpectation) {
      return skip('notInPreview');
    }
    if (expectation != null && !expectation.matches(fresh)) {
      return skip('changed');
    }
    if (!deviceLevel) {
      if (fresh.ownerUncertain || fresh.owner != memberId) {
        return skip('changed');
      }
    }
    final path = _pathOfKey(key);
    final bytes = await _deleteEntry(File(path));
    if (bytes <= 0) {
      if (!await _isSafeRegularFile(path)) {
        _removeFromIndex(path);
        return skip('missing');
      }
      return skip('deleteFailed');
    }
    _removeFromIndex(path);
    if (fresh.retained) _retained.remove(key);
    return CacheScopeItemOutcome(
      key: key,
      owner: fresh.owner,
      sizeBytes: fresh.sizeBytes,
      deleted: true,
      reclaimedBytes: bytes,
      reason: '',
    );
  }

  bool _isOwnedBy(StreamCacheEntryInfo info, String memberId) =>
      !info.ownerUncertain && info.owner == memberId;

  /// 预览「清理本档案缓存」：只统计归属于该成员且未保留/未固定的条目。
  Future<CacheScopePreview> previewMemberClear(
    String memberId, {
    bool isChild = false,
    bool includeRetained = false,
  }) async {
    final member = memberId.trim();
    final allEntries = await entries();
    var candidateEntries = 0;
    var candidateBytes = 0;
    var retainedSkipped = 0;
    var pinnedSkipped = 0;
    var uncertainSkipped = 0;
    var sharedEntries = 0;
    var otherMemberEntries = 0;
    var totalBytes = 0;
    final expectations = <String, CacheScopeExpectation>{};
    for (final info in allEntries) {
      totalBytes += info.sizeBytes;
      if (info.ownerUncertain) {
        uncertainSkipped++;
        continue;
      }
      if (info.owner.isEmpty) {
        sharedEntries++;
        continue;
      }
      if (info.owner != member) {
        otherMemberEntries++;
        continue;
      }
      if (info.pinned) {
        pinnedSkipped++;
        continue;
      }
      if (info.retained && !includeRetained) {
        retainedSkipped++;
        continue;
      }
      candidateEntries++;
      candidateBytes += info.sizeBytes;
      expectations[info.key] = CacheScopeExpectation.fromEntry(info);
    }
    return CacheScopePreview(
      memberId: member,
      deviceLevel: false,
      isChild: isChild,
      includeRetained: includeRetained,
      candidateEntries: candidateEntries,
      candidateBytes: candidateBytes,
      retainedSkipped: retainedSkipped,
      pinnedSkipped: pinnedSkipped,
      uncertainSkipped: uncertainSkipped,
      sharedEntries: sharedEntries,
      otherMemberEntries: otherMemberEntries,
      totalEntries: allEntries.length,
      totalBytes: totalBytes,
      expectations: expectations,
    );
  }

  /// 按成员范围清理缓存：只删除归属于 [memberId] 的未保留、未固定条目。
  /// 共享条目、其他成员条目、归属无法确认的旧条目一律不动。确认后执行时
  /// 传入预览生成的 [expected]，逐条复核条目未变化（含保留/固定状态）。
  Future<CacheScopeClearResult> clearMemberEntries(
    String memberId, {
    bool isChild = false,
    String? actingMemberId,
    bool includeRetained = false,
    Map<String, CacheScopeExpectation>? expected,
  }) async {
    final member = memberId.trim();
    CacheScopeClearResult rejected(String code, String message) =>
        CacheScopeClearResult(
          memberId: member,
          isChild: isChild,
          deviceLevel: false,
          rejected: true,
          rejectReason: code,
          rejectMessage: message,
          matchedEntries: 0,
          matchedBytes: 0,
          clearedEntries: 0,
          reclaimedBytes: 0,
          skippedEntries: 0,
          untouchedOtherEntries: 0,
          remainingBytes: _bytes,
          items: const <CacheScopeItemOutcome>[],
        );
    if (member.isEmpty || _looksLikePathValue(member)) {
      return rejected('memberRequired', '缺少当前档案，未执行清理');
    }
    final actor = (actingMemberId ?? member).trim();
    if (actor.isEmpty || actor != member) {
      return rejected('memberChanged', '当前档案已变化，清理已取消');
    }
    final allEntries = await entries();
    final items = <CacheScopeItemOutcome>[];
    var matched = 0;
    var matchedBytes = 0;
    var cleared = 0;
    var reclaimed = 0;
    var skipped = 0;
    var untouched = 0;
    for (final info in allEntries) {
      if (!_isOwnedBy(info, member)) {
        untouched++;
        continue;
      }
      matched++;
      matchedBytes += info.sizeBytes;
      final outcome = await _scopedDelete(
        info.key,
        memberId: member,
        deviceLevel: false,
        includeRetained: includeRetained,
        includeUncertain: false,
        expectation: expected?[info.key],
        requireExpectation: expected != null,
      );
      items.add(outcome);
      if (outcome.deleted) {
        cleared++;
        reclaimed += outcome.reclaimedBytes;
      } else {
        skipped++;
      }
    }
    return CacheScopeClearResult(
      memberId: member,
      isChild: isChild,
      deviceLevel: false,
      rejected: false,
      rejectReason: '',
      rejectMessage: '',
      matchedEntries: matched,
      matchedBytes: matchedBytes,
      clearedEntries: cleared,
      reclaimedBytes: reclaimed,
      skippedEntries: skipped,
      untouchedOtherEntries: untouched,
      remainingBytes: _bytes,
      items: items,
    );
  }

  /// 按成员范围压缩到配额：只淘汰该成员名下未保留/未固定的条目，直到设备
  /// 总占用回到配额内或该成员无可淘汰条目；不触碰其他成员、共享与旧归属
  /// 不确定条目。无法达到配额时通过 [CacheScopeCompressResult.excessRemainingBytes]
  /// 如实报告剩余超出量。
  Future<CacheScopeCompressResult> compressMemberToQuota(
    String memberId, {
    required int quotaMb,
    bool isChild = false,
    String? actingMemberId,
    bool includeRetained = false,
  }) async {
    final member = memberId.trim();
    CacheScopeCompressResult rejected(String code, String message) =>
        CacheScopeCompressResult(
          memberId: member,
          isChild: isChild,
          deviceLevel: false,
          rejected: true,
          rejectReason: code,
          rejectMessage: message,
          evictedEntries: 0,
          reclaimedBytes: 0,
          limitBytes: quotaMb <= 0 ? 0 : quotaMb * 1024 * 1024,
          remainingBytes: _bytes,
          memberRemainingBytes: 0,
          excessRemainingBytes: 0,
          skippedProtectedEntries: 0,
        );
    if (member.isEmpty || _looksLikePathValue(member)) {
      return rejected('memberRequired', '缺少当前档案，未执行压缩');
    }
    final actor = (actingMemberId ?? member).trim();
    if (actor.isEmpty || actor != member) {
      return rejected('memberChanged', '当前档案已变化，压缩已取消');
    }
    final limit = quotaMb <= 0 ? 0 : quotaMb * 1024 * 1024;
    final allEntries = await entries();
    int memberBytes(List<StreamCacheEntryInfo> list) => list
        .where((e) => _isOwnedBy(e, member))
        .fold<int>(0, (sum, e) => sum + e.sizeBytes);
    if (limit <= 0 || _bytes <= limit) {
      return CacheScopeCompressResult(
        memberId: member,
        isChild: isChild,
        deviceLevel: false,
        rejected: false,
        rejectReason: '',
        rejectMessage: '',
        evictedEntries: 0,
        reclaimedBytes: 0,
        limitBytes: limit,
        remainingBytes: _bytes,
        memberRemainingBytes: memberBytes(allEntries),
        excessRemainingBytes: limit <= 0
            ? 0
            : (_bytes - limit > 0 ? _bytes - limit : 0),
        skippedProtectedEntries: 0,
      );
    }
    final candidates =
        allEntries.where((e) {
          if (!_isOwnedBy(e, member)) return false;
          if (e.pinned) return false;
          if (e.retained && !includeRetained) return false;
          return true;
        }).toList()..sort((a, b) {
          final ta = _touched[_pathOfKey(a.key)];
          final tb = _touched[_pathOfKey(b.key)];
          if (ta == null && tb == null) return 0;
          if (ta == null) return -1;
          if (tb == null) return 1;
          return ta.compareTo(tb);
        });
    var evicted = 0;
    var reclaimed = 0;
    var skippedProtected = 0;
    for (final info in candidates) {
      if (_bytes <= limit) break;
      final outcome = await _scopedDelete(
        info.key,
        memberId: member,
        deviceLevel: false,
        includeRetained: includeRetained,
        includeUncertain: false,
        expectation: null,
      );
      if (outcome.deleted) {
        evicted++;
        reclaimed += outcome.reclaimedBytes;
      } else {
        skippedProtected++;
      }
    }
    final after = await entries();
    final remaining = _bytes;
    return CacheScopeCompressResult(
      memberId: member,
      isChild: isChild,
      deviceLevel: false,
      rejected: false,
      rejectReason: '',
      rejectMessage: '',
      evictedEntries: evicted,
      reclaimedBytes: reclaimed,
      limitBytes: limit,
      remainingBytes: remaining,
      memberRemainingBytes: memberBytes(after),
      excessRemainingBytes: remaining > limit ? remaining - limit : 0,
      skippedProtectedEntries: skippedProtected,
    );
  }

  /// 预览设备级缓存清理（成人显式操作）：范围覆盖所有档案，但跳过保留项、
  /// 固定/播放中项；归属无法确认的旧条目默认跳过。
  Future<CacheScopePreview> previewDeviceClear({
    required String actingMemberId,
    required bool isChild,
    bool includeRetained = false,
    bool includeUncertain = false,
  }) async {
    final allEntries = await entries();
    var candidateEntries = 0;
    var candidateBytes = 0;
    var retainedSkipped = 0;
    var pinnedSkipped = 0;
    var uncertainSkipped = 0;
    var sharedEntries = 0;
    var otherMemberEntries = 0;
    var totalBytes = 0;
    final expectations = <String, CacheScopeExpectation>{};
    for (final info in allEntries) {
      totalBytes += info.sizeBytes;
      if (info.pinned) {
        pinnedSkipped++;
        continue;
      }
      if (info.retained && !includeRetained) {
        retainedSkipped++;
        continue;
      }
      if (info.ownerUncertain && !includeUncertain) {
        uncertainSkipped++;
        continue;
      }
      if (info.owner.isEmpty) {
        sharedEntries++;
      } else if (info.owner != actingMemberId.trim()) {
        otherMemberEntries++;
      }
      candidateEntries++;
      candidateBytes += info.sizeBytes;
      expectations[info.key] = CacheScopeExpectation.fromEntry(info);
    }
    return CacheScopePreview(
      memberId: actingMemberId.trim(),
      deviceLevel: true,
      isChild: isChild,
      includeRetained: includeRetained,
      candidateEntries: candidateEntries,
      candidateBytes: candidateBytes,
      retainedSkipped: retainedSkipped,
      pinnedSkipped: pinnedSkipped,
      uncertainSkipped: uncertainSkipped,
      sharedEntries: sharedEntries,
      otherMemberEntries: otherMemberEntries,
      totalEntries: allEntries.length,
      totalBytes: totalBytes,
      expectations: expectations,
    );
  }

  /// 设备级清理：仅成人显式操作；儿童档案一律拒绝（不能借入口跨档）。
  Future<CacheScopeClearResult> clearDeviceEntries({
    required String actingMemberId,
    required bool isChild,
    bool includeRetained = false,
    bool includeUncertain = false,
    Map<String, CacheScopeExpectation>? expected,
  }) async {
    final actor = actingMemberId.trim();
    CacheScopeClearResult rejected(String code, String message) =>
        CacheScopeClearResult(
          memberId: actor,
          isChild: isChild,
          deviceLevel: true,
          rejected: true,
          rejectReason: code,
          rejectMessage: message,
          matchedEntries: 0,
          matchedBytes: 0,
          clearedEntries: 0,
          reclaimedBytes: 0,
          skippedEntries: 0,
          untouchedOtherEntries: 0,
          remainingBytes: _bytes,
          items: const <CacheScopeItemOutcome>[],
        );
    if (isChild) {
      return rejected('childNotAllowed', '儿童档案不能执行设备级缓存清理');
    }
    if (actor.isEmpty || _looksLikePathValue(actor)) {
      return rejected('memberRequired', '缺少当前档案，未执行清理');
    }
    final allEntries = await entries();
    final items = <CacheScopeItemOutcome>[];
    var cleared = 0;
    var reclaimed = 0;
    var skipped = 0;
    var untouched = 0;
    for (final info in allEntries) {
      final outcome = await _scopedDelete(
        info.key,
        memberId: actor,
        deviceLevel: true,
        includeRetained: includeRetained,
        includeUncertain: includeUncertain,
        expectation: expected?[info.key],
        requireExpectation: expected != null,
      );
      items.add(outcome);
      if (outcome.deleted) {
        cleared++;
        reclaimed += outcome.reclaimedBytes;
      } else if (outcome.reason == 'notInPreview') {
        untouched++;
      } else {
        skipped++;
      }
    }
    return CacheScopeClearResult(
      memberId: actor,
      isChild: isChild,
      deviceLevel: true,
      rejected: false,
      rejectReason: '',
      rejectMessage: '',
      matchedEntries: cleared + skipped,
      matchedBytes: items.fold<int>(0, (sum, e) => sum + e.sizeBytes),
      clearedEntries: cleared,
      reclaimedBytes: reclaimed,
      skippedEntries: skipped,
      untouchedOtherEntries: untouched,
      remainingBytes: _bytes,
      items: items,
    );
  }

  /// 设备级按配额压缩：仅成人显式操作；儿童档案拒绝。
  Future<CacheScopeCompressResult> compressDeviceToQuota({
    required int quotaMb,
    required String actingMemberId,
    required bool isChild,
    bool includeRetained = false,
    bool includeUncertain = false,
  }) async {
    final actor = actingMemberId.trim();
    CacheScopeCompressResult rejected(String code, String message) =>
        CacheScopeCompressResult(
          memberId: actor,
          isChild: isChild,
          deviceLevel: true,
          rejected: true,
          rejectReason: code,
          rejectMessage: message,
          evictedEntries: 0,
          reclaimedBytes: 0,
          limitBytes: quotaMb <= 0 ? 0 : quotaMb * 1024 * 1024,
          remainingBytes: _bytes,
          memberRemainingBytes: 0,
          excessRemainingBytes: 0,
          skippedProtectedEntries: 0,
        );
    if (isChild) {
      return rejected('childNotAllowed', '儿童档案不能执行设备级缓存压缩');
    }
    if (actor.isEmpty || _looksLikePathValue(actor)) {
      return rejected('memberRequired', '缺少当前档案，未执行压缩');
    }
    final limit = quotaMb <= 0 ? 0 : quotaMb * 1024 * 1024;
    final allEntries = await entries();
    if (limit <= 0 || _bytes <= limit) {
      return CacheScopeCompressResult(
        memberId: actor,
        isChild: isChild,
        deviceLevel: true,
        rejected: false,
        rejectReason: '',
        rejectMessage: '',
        evictedEntries: 0,
        reclaimedBytes: 0,
        limitBytes: limit,
        remainingBytes: _bytes,
        memberRemainingBytes: 0,
        excessRemainingBytes: 0,
        skippedProtectedEntries: 0,
      );
    }
    final candidates =
        allEntries.where((e) {
          if (e.pinned) return false;
          if (e.retained && !includeRetained) return false;
          if (e.ownerUncertain && !includeUncertain) return false;
          return true;
        }).toList()..sort((a, b) {
          final ta = _touched[_pathOfKey(a.key)];
          final tb = _touched[_pathOfKey(b.key)];
          if (ta == null && tb == null) return 0;
          if (ta == null) return -1;
          if (tb == null) return 1;
          return ta.compareTo(tb);
        });
    var evicted = 0;
    var reclaimed = 0;
    var skippedProtected = 0;
    for (final info in candidates) {
      if (_bytes <= limit) break;
      final outcome = await _scopedDelete(
        info.key,
        memberId: actor,
        deviceLevel: true,
        includeRetained: includeRetained,
        includeUncertain: includeUncertain,
        expectation: null,
      );
      if (outcome.deleted) {
        evicted++;
        reclaimed += outcome.reclaimedBytes;
      } else {
        skippedProtected++;
      }
    }
    final remaining = _bytes;
    return CacheScopeCompressResult(
      memberId: actor,
      isChild: isChild,
      deviceLevel: true,
      rejected: false,
      rejectReason: '',
      rejectMessage: '',
      evictedEntries: evicted,
      reclaimedBytes: reclaimed,
      limitBytes: limit,
      remainingBytes: remaining,
      memberRemainingBytes: 0,
      excessRemainingBytes: remaining > limit ? remaining - limit : 0,
      skippedProtectedEntries: skippedProtected,
    );
  }

  /// 清空缓存目录（设置页的「清空缓存」）。保留下载视频目录、保留项与固定项。
  Future<void> clear() async {
    await clearWithResult();
  }

  /// 当前占用字节数（设置页展示用）。
  Future<int> totalBytes() async {
    if (dir.isEmpty) return 0;
    await _ensureIndex();
    return _bytes;
  }

  /// 缓存条目数（下载管理页展示用；`downloads/` 不参与统计）。
  Future<int> entryCount() async {
    if (dir.isEmpty) return 0;
    await _ensureIndex();
    return _sizes.length;
  }
}

class StreamCacheEntry {
  const StreamCacheEntry({
    required this.file,
    required this.contentType,
    required this.length,
    this.sha256 = '',
    this.retained = false,
  });

  final File file;
  final String contentType;
  final int length;
  final String sha256;
  final bool retained;
}

/// 缓存条目信息（管理页/证据用）。
class StreamCacheEntryInfo {
  const StreamCacheEntryInfo({
    required this.key,
    required this.filePath,
    required this.sizeBytes,
    required this.contentType,
    required this.sha256,
    required this.complete,
    required this.persistable,
    required this.notPersistableReason,
    required this.retained,
    required this.pinned,
    required this.convertible,
    this.wholeResource = false,
    this.owner = '',
    this.ownerUncertain = false,
    this.localCopy = '',
    this.notConvertibleReason = '',
  });

  final String key;
  final String filePath;
  final int sizeBytes;
  final String contentType;
  final String sha256;
  final bool complete;
  final bool persistable;
  final String notPersistableReason;
  final bool retained;
  final bool pinned;

  /// 仅完整、允许保留、确认为整部资源且封装正确的条目可转离线副本。
  final bool convertible;

  /// 是否由宿主明确标记为完整资源（而非分片/图片/音频）。
  final bool wholeResource;

  /// 成员归属（成员 id；空 = 未指定/共享）。与保留状态、本地副本引用分开保存。
  final String owner;

  /// 旧版本路径归属迁移后无法确认归属：保守处理，不向其他成人展示、
  /// 不参与按成员清理，也不自动转换。
  final bool ownerUncertain;

  /// 转离线时写入的本地副本路径引用（不写入 `owner`）。
  final String localCopy;

  /// 不可转换时的原因说明。
  final String notConvertibleReason;

  Map<String, dynamic> toJson() => {
    'key': key,
    'sizeBytes': sizeBytes,
    'contentType': contentType,
    'sha256': sha256,
    'complete': complete,
    'persistable': persistable,
    if (notPersistableReason.isNotEmpty)
      'notPersistableReason': notPersistableReason,
    'retained': retained,
    'pinned': pinned,
    'convertible': convertible,
    'wholeResource': wholeResource,
    if (owner.isNotEmpty) 'owner': owner,
    if (ownerUncertain) 'ownerUncertain': true,
    if (localCopy.isNotEmpty) 'hasLocalCopy': true,
    if (notConvertibleReason.isNotEmpty)
      'notConvertibleReason': notConvertibleReason,
  };
}

class CacheOfflineConversion {
  const CacheOfflineConversion({
    required this.ok,
    required this.bytes,
    required this.sha256,
    required this.failure,
    required this.message,
  });

  const CacheOfflineConversion.failed(this.failure, this.message)
    : ok = false,
      bytes = 0,
      sha256 = '';

  final bool ok;
  final int bytes;
  final String sha256;
  final String failure;
  final String message;

  Map<String, dynamic> toJson() => {
    'ok': ok,
    'bytes': bytes,
    'sha256': sha256,
    'failure': failure,
    'message': message,
  };
}

class CacheCompactionResult {
  const CacheCompactionResult({
    required this.reclaimedBytes,
    required this.evictedEntries,
    required this.remainingBytes,
    required this.limitBytes,
  });

  final int reclaimedBytes;
  final int evictedEntries;
  final int remainingBytes;
  final int limitBytes;

  Map<String, dynamic> toJson() => {
    'reclaimedBytes': reclaimedBytes,
    'evictedEntries': evictedEntries,
    'remainingBytes': remainingBytes,
    'limitBytes': limitBytes,
  };
}

/// 清理/压缩前生成的条目快照：执行时逐条比对，确认期间切档、改保留状态
/// 或条目内容变化时跳过而不是按旧预览删除。
class CacheScopeExpectation {
  const CacheScopeExpectation({
    required this.key,
    required this.sha256,
    required this.sizeBytes,
    required this.retained,
    required this.pinned,
    required this.owner,
    required this.ownerUncertain,
    required this.localCopy,
  });

  factory CacheScopeExpectation.fromEntry(StreamCacheEntryInfo entry) =>
      CacheScopeExpectation(
        key: entry.key,
        sha256: entry.sha256,
        sizeBytes: entry.sizeBytes,
        retained: entry.retained,
        pinned: entry.pinned,
        owner: entry.owner,
        ownerUncertain: entry.ownerUncertain,
        localCopy: entry.localCopy,
      );

  final String key;
  final String sha256;
  final int sizeBytes;
  final bool retained;
  final bool pinned;
  final String owner;
  final bool ownerUncertain;
  final String localCopy;

  bool matches(StreamCacheEntryInfo entry) =>
      entry.key == key &&
      entry.sha256 == sha256 &&
      entry.sizeBytes == sizeBytes &&
      entry.retained == retained &&
      entry.pinned == pinned &&
      entry.owner == owner &&
      entry.ownerUncertain == ownerUncertain &&
      entry.localCopy == localCopy;

  Map<String, dynamic> toJson() => {
    'key': key,
    'sha256': sha256,
    'sizeBytes': sizeBytes,
    'retained': retained,
    'pinned': pinned,
    'owner': owner,
    if (ownerUncertain) 'ownerUncertain': true,
    if (localCopy.isNotEmpty) 'hasLocalCopy': true,
  };
}

class CacheScopePreview {
  const CacheScopePreview({
    required this.memberId,
    required this.deviceLevel,
    required this.isChild,
    required this.includeRetained,
    required this.candidateEntries,
    required this.candidateBytes,
    required this.retainedSkipped,
    required this.pinnedSkipped,
    required this.uncertainSkipped,
    required this.sharedEntries,
    required this.otherMemberEntries,
    required this.totalEntries,
    required this.totalBytes,
    required this.expectations,
  });

  final String memberId;
  final bool deviceLevel;
  final bool isChild;
  final bool includeRetained;
  final int candidateEntries;
  final int candidateBytes;
  final int retainedSkipped;
  final int pinnedSkipped;
  final int uncertainSkipped;
  final int sharedEntries;
  final int otherMemberEntries;
  final int totalEntries;
  final int totalBytes;
  final Map<String, CacheScopeExpectation> expectations;

  Map<String, dynamic> toJson() => {
    'memberId': memberId,
    'deviceLevel': deviceLevel,
    'isChild': isChild,
    'includeRetained': includeRetained,
    'candidateEntries': candidateEntries,
    'candidateBytes': candidateBytes,
    'retainedSkipped': retainedSkipped,
    'pinnedSkipped': pinnedSkipped,
    'uncertainSkipped': uncertainSkipped,
    'sharedEntries': sharedEntries,
    'otherMemberEntries': otherMemberEntries,
    'totalEntries': totalEntries,
    'totalBytes': totalBytes,
    'expectedEntries': expectations.length,
  };
}

class CacheScopeItemOutcome {
  const CacheScopeItemOutcome({
    required this.key,
    required this.owner,
    required this.sizeBytes,
    required this.deleted,
    required this.reclaimedBytes,
    required this.reason,
  });

  final String key;
  final String owner;
  final int sizeBytes;
  final bool deleted;
  final int reclaimedBytes;
  final String reason;

  Map<String, dynamic> toJson() => {
    'key': key,
    if (owner.isNotEmpty) 'owner': owner,
    'sizeBytes': sizeBytes,
    'deleted': deleted,
    'reclaimedBytes': reclaimedBytes,
    if (reason.isNotEmpty) 'reason': reason,
  };
}

class CacheScopeClearResult {
  const CacheScopeClearResult({
    required this.memberId,
    required this.isChild,
    required this.deviceLevel,
    required this.rejected,
    required this.rejectReason,
    required this.rejectMessage,
    required this.matchedEntries,
    required this.matchedBytes,
    required this.clearedEntries,
    required this.reclaimedBytes,
    required this.skippedEntries,
    required this.untouchedOtherEntries,
    required this.remainingBytes,
    required this.items,
  });

  final String memberId;
  final bool isChild;
  final bool deviceLevel;
  final bool rejected;
  final String rejectReason;
  final String rejectMessage;
  final int matchedEntries;
  final int matchedBytes;
  final int clearedEntries;
  final int reclaimedBytes;
  final int skippedEntries;
  final int untouchedOtherEntries;
  final int remainingBytes;
  final List<CacheScopeItemOutcome> items;

  Map<String, dynamic> toJson() => {
    'memberId': memberId,
    'isChild': isChild,
    'deviceLevel': deviceLevel,
    'rejected': rejected,
    if (rejectReason.isNotEmpty) 'rejectReason': rejectReason,
    if (rejectMessage.isNotEmpty) 'rejectMessage': rejectMessage,
    'matchedEntries': matchedEntries,
    'matchedBytes': matchedBytes,
    'clearedEntries': clearedEntries,
    'reclaimedBytes': reclaimedBytes,
    'skippedEntries': skippedEntries,
    'untouchedOtherEntries': untouchedOtherEntries,
    'remainingBytes': remainingBytes,
    'items': items.map((e) => e.toJson()).toList(),
  };
}

class CacheScopeCompressResult {
  const CacheScopeCompressResult({
    required this.memberId,
    required this.isChild,
    required this.deviceLevel,
    required this.rejected,
    required this.rejectReason,
    required this.rejectMessage,
    required this.evictedEntries,
    required this.reclaimedBytes,
    required this.limitBytes,
    required this.remainingBytes,
    required this.memberRemainingBytes,
    required this.excessRemainingBytes,
    required this.skippedProtectedEntries,
  });

  final String memberId;
  final bool isChild;
  final bool deviceLevel;
  final bool rejected;
  final String rejectReason;
  final String rejectMessage;
  final int evictedEntries;
  final int reclaimedBytes;
  final int limitBytes;
  final int remainingBytes;
  final int memberRemainingBytes;
  final int excessRemainingBytes;
  final int skippedProtectedEntries;

  Map<String, dynamic> toJson() => {
    'memberId': memberId,
    'isChild': isChild,
    'deviceLevel': deviceLevel,
    'rejected': rejected,
    if (rejectReason.isNotEmpty) 'rejectReason': rejectReason,
    if (rejectMessage.isNotEmpty) 'rejectMessage': rejectMessage,
    'evictedEntries': evictedEntries,
    'reclaimedBytes': reclaimedBytes,
    'limitBytes': limitBytes,
    'remainingBytes': remainingBytes,
    'memberRemainingBytes': memberRemainingBytes,
    'excessRemainingBytes': excessRemainingBytes,
    'skippedProtectedEntries': skippedProtectedEntries,
  };
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// 写入器：一边转发给播放器，一边把同样的字节写进 `<key>.tmp`，
/// 流正常结束后校验写入长度、rename 成正式条目并记录 content-type、
/// 长度与 SHA-256。
class StreamCacheWriter {
  StreamCacheWriter._({
    required this.cache,
    required this.key,
    required this.entry,
    required this.tmp,
    required this.sink,
    required this.contentType,
    required this.expectedLength,
    required this.persistable,
    required this.notPersistableReason,
    required this.wholeResource,
    required this.owner,
  }) {
    _hash = sha256.startChunkedConversion(_digestSink);
  }

  final StreamDiskCache cache;
  final String key;
  final File entry;
  final File tmp;
  final IOSink sink;
  final String contentType;
  final int expectedLength;
  final bool persistable;
  final String notPersistableReason;
  final bool wholeResource;
  final String owner;
  final _DigestSink _digestSink = _DigestSink();
  late final ByteConversionSink _hash;
  bool _done = false;
  bool _committed = false;
  String _failure = '';
  int _written = 0;

  bool get committed => _committed;
  String get failure => _failure;

  void add(List<int> chunk) {
    if (_done) return;
    try {
      sink.add(chunk);
      _hash.add(chunk);
      _written += chunk.length;
    } catch (_) {
      _done = true;
    }
  }

  Future<void> commit() async {
    if (_done) return;
    _done = true;
    try {
      await sink.close();
      if (_written <= 0 || (expectedLength > 0 && _written != expectedLength)) {
        _failure = 'incomplete';
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        return;
      }
      _hash.close();
      final digest = _digestSink.value?.toString() ?? '';
      if (await entry.exists()) {
        try {
          await entry.delete();
        } catch (_) {}
      }
      await tmp.rename(entry.path);
      try {
        final rawOwner = owner.trim();
        final ownerIsPath = StreamDiskCache._looksLikePathValue(rawOwner);
        await File('${entry.path}.json').writeAsString(
          jsonEncode({
            'type': contentType,
            'length': _written,
            'sha256': digest,
            'complete': true,
            'persistable': persistable,
            'wholeResource': wholeResource,
            if (rawOwner.isNotEmpty && !ownerIsPath) 'owner': rawOwner,
            if (ownerIsPath) 'ownerUncertain': true,
            if (ownerIsPath) 'localCopy': rawOwner,
            if (!persistable)
              'reason': notPersistableReason.trim().isNotEmpty
                  ? notPersistableReason.trim()
                  : '未声明为完整可保留资源（分片、图片、音频或受限流不可转离线）',
            'createdAt': DateTime.now().millisecondsSinceEpoch,
          }),
        );
      } catch (_) {}
      // 记账用实际写入量：上游截断时按声明长度会少算占用。
      cache._put(entry.path, _written, contentType);
      cache._types[entry.path] = contentType;
      cache._sha[entry.path] = digest;
      _committed = true;
    } catch (_) {
      await abort();
    }
  }

  Future<void> abort() async {
    _done = true;
    try {
      await sink.close();
    } catch (_) {}
    try {
      if (await tmp.exists()) await tmp.delete();
    } catch (_) {}
  }
}
