import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// 便携数据目录名：放在软件安装目录内。
///
/// 不能叫 `data`——那是 Flutter 自带 `data/app.so`、`data/flutter_assets` 的位置。
const portableDataDirName = 'userdata';

/// 把应用数据目录与运行时下载目录切到软件安装目录（`<exe 目录>/userdata`）。
///
/// 之前这些都在 `%APPDATA%\com.kniephos\MisaTV`（JRE / Python / 加固壳桥 / mpv
/// 整合包 / aria2 / jar 缓存 / 订阅与登录态）。改为便携目录后，复制/移动整个
/// 软件文件夹即可连带数据与运行时一起搬走；升级解压到同一目录也不会丢。
///
/// 首次启用时把旧目录整体搬过来（同盘 rename，跨盘/占用退化为复制）。
/// 安装目录不可写（如装进 Program Files）或调试运行时返回 null，调用方继续用
/// 系统默认目录，避免应用因写权限直接不可用。
Future<String?> enablePortableAppData() async {
  if (!Platform.isWindows) return null;
  // 调试运行的 exe 在 build 目录：不搬用户真实数据，免得每次换构建目录都重新搬一遍。
  if (kDebugMode) return null;

  final target = Directory(
    p.join(File(Platform.resolvedExecutable).parent.path, portableDataDirName),
  );
  if (!_writable(target)) return null;

  if (!File(p.join(target.path, 'shared_preferences.json')).existsSync()) {
    final appData = Platform.environment['APPDATA'] ?? '';
    if (appData.isNotEmpty) {
      // 旧名目录先搬，随后当前名目录覆盖合并（同名文件以较新的 MisaTV 为准）。
      for (final path in [
        p.join(appData, 'com.kniephos', 'Kniephos'),
        p.join(appData, 'com.kniephos', 'MisaTV'),
      ]) {
        final from = Directory(path);
        if (from.existsSync()) await _moveInto(from, target);
      }
    }
  }

  // 之后所有 getApplicationSupportDirectory()（运行时目录、缓存、中继 fileRoot…）
  // 与 shared_preferences 都落到便携目录。
  PathProviderPlatform.instance = _PortablePathProvider(target.path);
  SharedPreferencesStorePlatform.instance = PortablePrefsStore(target.path);
  return target.path;
}

/// 重新从磁盘读取偏好。
///
/// 独立播放器窗口（另一个引擎）写入的进度/设置，主窗口必须显式 reload
/// 才能看到；本工程自带的 PortablePrefsStore 还有一层文件缓存，先失效。
Future<void> reloadPortablePrefs() async {
  final store = SharedPreferencesStorePlatform.instance;
  if (store is PortablePrefsStore) store.invalidateCache();
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
  } catch (_) {
    // 读取失败时保持当前内存值
  }
}

bool _writable(Directory dir) {
  try {
    dir.createSync(recursive: true);
    final probe = File(p.join(dir.path, '.write-test'));
    probe.writeAsStringSync('ok', flush: true);
    probe.deleteSync();
    return true;
  } catch (_) {
    return false;
  }
}

/// 把旧数据目录搬到便携目录：能整目录改名就改名，否则「偏好文件优先」复制后删源。
///
/// 注意：**绝不能删已存在的 to 目录**。老实现里 `to.listSync().isEmpty` 就
/// `to.delete(recursive: true)` 再 rename —— 只要迁移中途任一步失败（跨盘、
/// 杀软锁文件、进程被杀），用户看到的就是「userdata 整个消失」。
/// 现在只允许 rename 到一个**不存在**的目标；已存在就走逐文件合并复制。
Future<void> _moveInto(Directory from, Directory to) async {
  try {
    if (!to.existsSync()) {
      await from.rename(to.path);
      await _writeMarker(to);
      return;
    }
    // 目标已存在：只在两边都没有偏好文件时才做整目录替换（此时没有数据可丢）。
    final toHasPrefs = File(p.join(to.path, 'shared_preferences.json'))
        .existsSync();
    final fromHasPrefs = File(p.join(from.path, 'shared_preferences.json'))
        .existsSync();
    if (!toHasPrefs && !fromHasPrefs && to.listSync().isEmpty) {
      from.renameSync(to.path);
      await _writeMarker(to);
      return;
    }
  } catch (_) {
    // 跨盘 / 被占用 → 走复制
  }
  try {
    await _copyInto(from, to);
    await _writeMarker(to);
    // 复制成功才删源；删不掉（杀软/占用）就留作备份。
    try {
      await from.delete(recursive: true);
    } catch (_) {}
  } catch (_) {
    // 极端情况（无权限）：保留原目录，按新目录重新开始（不影响启动）。
  }
}

Future<void> _writeMarker(Directory to) async {
  try {
    await File(p.join(to.path, '.migrated-portable'))
        .writeAsString('portable', flush: true);
  } catch (_) {}
}

Future<void> _copyInto(Directory from, Directory to) async {
  await to.create(recursive: true);
  // 偏好文件最小也最重要：先拷它，哪怕后面大目录复制被打断也不丢订阅与登录态。
  final prefs = File(p.join(from.path, 'shared_preferences.json'));
  if (prefs.existsSync()) {
    try {
      await prefs.copy(p.join(to.path, 'shared_preferences.json'));
    } catch (_) {}
  }
  await for (final entity in from.list(followLinks: false)) {
    final name = p.basename(entity.path);
    if (name == 'shared_preferences.json') continue;
    final targetPath = p.join(to.path, name);
    if (entity is Directory) {
      await _copyInto(entity, Directory(targetPath));
    } else if (entity is File) {
      try {
        await entity.copy(targetPath);
      } catch (_) {
        // 被占用/正在写入的单文件跳过
      }
    }
  }
}

/// 只改写 support 目录，临时目录 / 文档 / 下载等仍用系统默认位置。
class _PortablePathProvider extends PathProviderPlatform {
  _PortablePathProvider(this.root) : _delegate = PathProviderPlatform.instance;

  final String root;
  final PathProviderPlatform _delegate;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getApplicationCachePath() =>
      _delegate.getApplicationCachePath();

  @override
  Future<String?> getTemporaryPath() => _delegate.getTemporaryPath();

  @override
  Future<String?> getApplicationDocumentsPath() =>
      _delegate.getApplicationDocumentsPath();

  @override
  Future<String?> getLibraryPath() => _delegate.getLibraryPath();

  @override
  Future<String?> getDownloadsPath() => _delegate.getDownloadsPath();

  @override
  Future<String?> getExternalStoragePath() =>
      _delegate.getExternalStoragePath();

  @override
  Future<List<String>?> getExternalCachePaths() =>
      _delegate.getExternalCachePaths();

  @override
  Future<List<String>?> getExternalStoragePaths({StorageDirectory? type}) =>
      _delegate.getExternalStoragePaths(type: type);
}

typedef _CreateMutexNative = Pointer<Void> Function(
  Pointer<Void> attributes,
  Int32 initialOwner,
  Pointer<Utf16> name,
);
typedef _CreateMutexDart = Pointer<Void> Function(
  Pointer<Void> attributes,
  int initialOwner,
  Pointer<Utf16> name,
);

typedef _WaitForSingleObjectNative = Uint32 Function(
  Pointer<Void> handle,
  Uint32 milliseconds,
);
typedef _WaitForSingleObjectDart = int Function(
  Pointer<Void> handle,
  int milliseconds,
);

typedef _ReleaseMutexNative = Int32 Function(Pointer<Void> handle);
typedef _ReleaseMutexDart = int Function(Pointer<Void> handle);

typedef _CloseHandleNative = Int32 Function(Pointer<Void> handle);
typedef _CloseHandleDart = int Function(Pointer<Void> handle);

typedef _ReplaceFileNative = Int32 Function(
  Pointer<Utf16> replacedFile,
  Pointer<Utf16> replacementFile,
  Pointer<Utf16> backupFile,
  Uint32 replaceFlags,
  Pointer<Void> exclude,
  Pointer<Void> reserved,
);
typedef _ReplaceFileDart = int Function(
  Pointer<Utf16> replacedFile,
  Pointer<Utf16> replacementFile,
  Pointer<Utf16> backupFile,
  int replaceFlags,
  Pointer<Void> exclude,
  Pointer<Void> reserved,
);

/// Windows 文件替换与进程间协调所需的最小 Win32 API。
class _WindowsPrefsApi {
  _WindowsPrefsApi._(DynamicLibrary kernel32) {
    _createMutex = kernel32
        .lookupFunction<_CreateMutexNative, _CreateMutexDart>('CreateMutexW');
    _waitForSingleObject = kernel32
        .lookupFunction<_WaitForSingleObjectNative, _WaitForSingleObjectDart>(
          'WaitForSingleObject',
        );
    _releaseMutex = kernel32
        .lookupFunction<_ReleaseMutexNative, _ReleaseMutexDart>('ReleaseMutex');
    _closeHandle = kernel32
        .lookupFunction<_CloseHandleNative, _CloseHandleDart>('CloseHandle');
    _replaceFile = kernel32
        .lookupFunction<_ReplaceFileNative, _ReplaceFileDart>('ReplaceFileW');
  }

  static _WindowsPrefsApi? _instance;
  static _WindowsPrefsApi get instance =>
      _instance ??= _WindowsPrefsApi._(DynamicLibrary.open('kernel32.dll'));

  late final _CreateMutexDart _createMutex;
  late final _WaitForSingleObjectDart _waitForSingleObject;
  late final _ReleaseMutexDart _releaseMutex;
  late final _CloseHandleDart _closeHandle;
  late final _ReplaceFileDart _replaceFile;

  Pointer<Void>? createMutex(String name) {
    final nativeName = name.toNativeUtf16();
    try {
      return _createMutex(Pointer<Void>.fromAddress(0), 0, nativeName);
    } finally {
      malloc.free(nativeName);
    }
  }

  int waitForSingleObject(Pointer<Void> handle) =>
      _waitForSingleObject(handle, 0);

  bool releaseMutex(Pointer<Void> handle) => _releaseMutex(handle) != 0;

  bool closeHandle(Pointer<Void> handle) => _closeHandle(handle) != 0;

  bool replaceFile(String replacedPath, String replacementPath) {
    final replaced = replacedPath.toNativeUtf16();
    final replacement = replacementPath.toNativeUtf16();
    final noBackup = Pointer<Utf16>.fromAddress(0);
    final noExclude = Pointer<Void>.fromAddress(0);
    final noReserved = Pointer<Void>.fromAddress(0);
    try {
      // 同目录、同卷原子替换；失败时 Win32 保留旧主文件和 replacement。
      return _replaceFile(
            replaced,
            replacement,
            noBackup,
            0,
            noExclude,
            noReserved,
          ) !=
          0;
    } finally {
      malloc.free(replaced);
      malloc.free(replacement);
    }
  }
}

const _waitObject0 = 0;
const _waitAbandoned0 = 0x80;
const _waitTimeout = 0x102;
const _mutexTimeout = Duration(seconds: 10);
const _mutexPollInterval = Duration(milliseconds: 20);

Future<Pointer<Void>?> _acquirePortablePrefsMutex(String name) async {
  try {
    final api = _WindowsPrefsApi.instance;
    final handle = api.createMutex(name);
    if (handle == null) return null;

    try {
      final stopwatch = Stopwatch()..start();
      while (stopwatch.elapsed < _mutexTimeout) {
        final result = api.waitForSingleObject(handle);
        if (result == _waitObject0 || result == _waitAbandoned0) return handle;
        if (result != _waitTimeout) break;
        // 非阻塞轮询后主动让出事件循环，避免 mutex 等待卡住 Flutter UI。
        await Future<void>.delayed(_mutexPollInterval);
      }
    } catch (_) {
      try {
        api.closeHandle(handle);
      } catch (_) {}
      return null;
    }

    try {
      api.closeHandle(handle);
    } catch (_) {}
    return null;
  } catch (_) {
    return null;
  }
}

void _releasePortablePrefsMutex(Pointer<Void> handle) {
  try {
    _WindowsPrefsApi.instance.releaseMutex(handle);
  } catch (_) {}
  try {
    _WindowsPrefsApi.instance.closeHandle(handle);
  } catch (_) {}
}

class _PortablePrefsMutexUnavailable implements Exception {
  const _PortablePrefsMutexUnavailable();
}

/// shared_preferences 的 Windows 实现固定读 `PathProviderWindows()`，不跟随
/// [PathProviderPlatform.instance]，所以这里自带一个同样格式（JSON 全量映射）
/// 的文件存储，把 `shared_preferences.json` 落到便携目录。
class PortablePrefsStore extends SharedPreferencesStorePlatform {
  factory PortablePrefsStore(
    String root, {
    bool Function(File mainFile, File tempFile)? replace,
  }) => PortablePrefsStore._(root, replace);

  PortablePrefsStore._(this.root, this._replace)
    : _rootPath = p.normalize(p.absolute(root));

  final String root;
  final String _rootPath;
  final bool Function(File mainFile, File tempFile)? _replace;

  static const _defaultPrefix = 'flutter.';
  static final Map<String, Future<void>> _rootTails = {};

  Map<String, Object>? _cache;
  int _cacheEpoch = 0;

  String get _rootIdentity =>
      Platform.isWindows ? _rootPath.toLowerCase() : _rootPath;

  late final String _rootId = sha256
      .convert(utf8.encode(_rootIdentity))
      .toString();

  String get _mutexName => 'Local\\MisaTV.PortablePrefs.$_rootId';

  /// 丢弃文件缓存，下次读取重新从磁盘加载。
  ///
  /// 独立播放器窗口是另一个 Flutter 引擎/isolate，它写回的历史与设置
  /// 主窗口看不到；同步前必须先让本 isolate 的缓存失效。
  void invalidateCache() {
    _cache = null;
    _cacheEpoch++;
  }

  File get _file => File(p.join(_rootPath, 'shared_preferences.json'));

  /// 同一 isolate 内按 root 串行；每个队列尾只表示“前面已结束”，不传播异常。
  static Future<T> _serializedByRoot<T>(
    String rootId,
    Future<T> Function() action,
  ) {
    final previous = _rootTails[rootId] ?? Future<void>.value();
    final gate = Completer<void>();
    final result = previous.then((_) async {
      try {
        return await action();
      } finally {
        if (identical(_rootTails[rootId], gate.future)) {
          _rootTails.remove(rootId);
        }
        gate.complete();
      }
    });
    _rootTails[rootId] = gate.future;
    return result;
  }

  Future<T> _serialized<T>(
    FutureOr<T> Function() action, {
    FutureOr<T> Function()? withoutMutex,
  }) {
    return _serializedByRoot<T>(_rootId, () async {
      if (!Platform.isWindows) return action();

      final mutex = await _acquirePortablePrefsMutex(_mutexName);
      if (mutex == null) {
        // 读取仍可原子读取主文件；只是不落盘恢复，避免绕过写锁。
        if (withoutMutex != null) return withoutMutex();
        throw const _PortablePrefsMutexUnavailable();
      }
      try {
        final result = action();
        // Win32 mutex 归调用线程所有。Dart isolate 在 await 后可能迁移线程，
        // 因此 Windows 事务在获取锁后必须同步完成，不能再插入异步文件 I/O。
        if (result is Future<T>) return await result;
        return result;
      } finally {
        _releasePortablePrefsMutex(mutex);
      }
    });
  }

  Map<String, Object>? _decodePreferences(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final data = <String, Object>{};
    for (final entry in decoded.entries) {
      final value = entry.value;
      if (value != null) data[entry.key.toString()] = value as Object;
    }
    return data;
  }

  Future<Map<String, Object>> _load({
    bool forceReload = false,
    bool persistRecovery = true,
  }) async {
    if (!forceReload) {
      final cached = _cache;
      if (cached != null) return cached;
    }

    final epoch = _cacheEpoch;
    final data = <String, Object>{};
    try {
      final file = _file;
      var raw = '';
      if (await file.exists()) raw = await file.readAsString();
      File? recoveryFile;
      var recovered = false;

      // 只有空主文件才尝试 .tmp；正常主文件绝不读取陈旧 .tmp。
      if (raw.trim().isEmpty) {
        final temp = File('${file.path}.tmp');
        if (await temp.exists()) {
          try {
            final recoveredRaw = await temp.readAsString();
            if (recoveredRaw.trim().isNotEmpty) {
              final recoveredData = _decodePreferences(recoveredRaw);
              if (recoveredData != null) {
                data.addAll(recoveredData);
                recoveryFile = temp;
                recovered = true;
              }
            }
          } catch (_) {}
        }
      }

      if (!recovered && raw.isNotEmpty) {
        data.addAll(_decodePreferences(raw) ?? const <String, Object>{});
      }

      if (recovered && persistRecovery && recoveryFile != null) {
        // 恢复也是一次写事务，必须经过安全替换，不能 copy 覆盖主文件。
        try {
          await _replaceFiles(file, recoveryFile);
        } catch (_) {}
      }
    } catch (_) {
      // 损坏时按空偏好处理（与原插件一致）
    }
    // 读取期间若有人显式 invalidateCache，不用旧结果重新填回缓存。
    if (epoch == _cacheEpoch) _cache = data;
    return data;
  }

  Future<bool> _replaceFiles(File file, File temp) async {
    final replace = _replace;
    if (replace != null) return replace(file, temp);

    if (!Platform.isWindows) {
      // POSIX rename 原子覆盖同目录目标。
      await temp.rename(file.path);
      return true;
    }

    if (!await file.exists()) {
      // 首次写入没有旧文件可替换；同目录 rename 同样是原子移动。
      await temp.rename(file.path);
      return true;
    }

    // Windows 覆盖已有文件只能用 ReplaceFileW，绝不能 DeleteFile + rename。
    return _WindowsPrefsApi.instance.replaceFile(file.path, temp.path);
  }

  bool _replaceFilesSync(File file, File temp) {
    final replace = _replace;
    if (replace != null) return replace(file, temp);

    if (!Platform.isWindows || !file.existsSync()) {
      temp.renameSync(file.path);
      return true;
    }

    return _WindowsPrefsApi.instance.replaceFile(file.path, temp.path);
  }

  Future<bool> _save(Map<String, Object> data) async {
    final file = _file;
    final temp = File('${file.path}.tmp');
    try {
      await file.parent.create(recursive: true);
      await temp.writeAsString(jsonEncode(data), flush: true);
      return await _replaceFiles(file, temp);
    } catch (_) {
      // 不删除 .tmp：替换失败时它保留最新数据，旧主文件也保持不动。
      return false;
    }
  }

  bool _saveSync(Map<String, Object> data) {
    final file = _file;
    final temp = File('${file.path}.tmp');
    try {
      file.parent.createSync(recursive: true);
      temp.writeAsStringSync(jsonEncode(data), flush: true);
      return _replaceFilesSync(file, temp);
    } catch (_) {
      return false;
    }
  }

  Map<String, Object> _loadSync({
    bool forceReload = false,
    bool persistRecovery = true,
  }) {
    if (!forceReload) {
      final cached = _cache;
      if (cached != null) return cached;
    }

    final epoch = _cacheEpoch;
    final data = <String, Object>{};
    try {
      final file = _file;
      final raw = file.existsSync() ? file.readAsStringSync() : '';
      File? recoveryFile;
      var recovered = false;

      if (raw.trim().isEmpty) {
        final temp = File('${file.path}.tmp');
        if (temp.existsSync()) {
          try {
            final recoveredRaw = temp.readAsStringSync();
            if (recoveredRaw.trim().isNotEmpty) {
              final recoveredData = _decodePreferences(recoveredRaw);
              if (recoveredData != null) {
                data.addAll(recoveredData);
                recoveryFile = temp;
                recovered = true;
              }
            }
          } catch (_) {}
        }
      }

      if (!recovered && raw.isNotEmpty) {
        data.addAll(_decodePreferences(raw) ?? const <String, Object>{});
      }

      if (recovered && persistRecovery && recoveryFile != null) {
        try {
          _replaceFilesSync(file, recoveryFile);
        } catch (_) {}
      }
    } catch (_) {
      // 损坏时按空偏好处理（与原插件一致）
    }
    if (epoch == _cacheEpoch) _cache = data;
    return data;
  }

  Future<bool> _mutateAsync(void Function(Map<String, Object>) update) async {
    final epoch = _cacheEpoch;
    // 写事务必须忽略旧 cache，在锁内读取其它实例/窗口刚落盘的数据。
    final data = await _load(forceReload: true);
    update(data);
    final saved = await _save(data);
    if (saved) {
      if (epoch == _cacheEpoch) _cache = Map<String, Object>.from(data);
    } else {
      invalidateCache();
    }
    return saved;
  }

  bool _mutateSync(void Function(Map<String, Object>) update) {
    final epoch = _cacheEpoch;
    final data = _loadSync(forceReload: true);
    update(data);
    final saved = _saveSync(data);
    if (saved) {
      if (epoch == _cacheEpoch) _cache = Map<String, Object>.from(data);
    } else {
      invalidateCache();
    }
    return saved;
  }

  Future<bool> _mutate(void Function(Map<String, Object>) update) async {
    try {
      return await _serialized<bool>(
        () => Platform.isWindows ? _mutateSync(update) : _mutateAsync(update),
      );
    } on _PortablePrefsMutexUnavailable {
      return false;
    }
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      _mutate((data) => data[key] = value);

  @override
  Future<bool> remove(String key) => _mutate((data) => data.remove(key));

  @override
  Future<bool> clear() => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  Future<bool> clearWithPrefix(String prefix) => clearWithParameters(
    ClearParameters(filter: PreferencesFilter(prefix: prefix)),
  );

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) {
    final filter = parameters.filter;
    return _mutate(
      (data) => data.removeWhere(
        (key, _) =>
            key.startsWith(filter.prefix) &&
            (filter.allowList?.contains(key) ?? true),
      ),
    );
  }

  @override
  Future<Map<String, Object>> getAll() => getAllWithParameters(
    GetAllParameters(filter: PreferencesFilter(prefix: _defaultPrefix)),
  );

  @override
  Future<Map<String, Object>> getAllWithPrefix(String prefix) =>
      getAllWithParameters(
        GetAllParameters(filter: PreferencesFilter(prefix: prefix)),
      );

  Map<String, Object> _filtered(
    Map<String, Object> data,
    GetAllParameters parameters,
  ) {
    final filter = parameters.filter;
    final result = Map<String, Object>.from(data);
    result.removeWhere(
      (key, _) =>
          !key.startsWith(filter.prefix) ||
          !(filter.allowList?.contains(key) ?? true),
    );
    return result;
  }

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) {
    Map<String, Object> readSync({bool persistRecovery = true}) =>
        _filtered(_loadSync(persistRecovery: persistRecovery), parameters);
    Future<Map<String, Object>> readAsync({
      bool persistRecovery = true,
    }) async =>
        _filtered(await _load(persistRecovery: persistRecovery), parameters);

    return _serialized<Map<String, Object>>(
      () => Platform.isWindows ? readSync() : readAsync(),
      withoutMutex: () => Platform.isWindows
          ? readSync(persistRecovery: false)
          : readAsync(persistRecovery: false),
    );
  }
}
