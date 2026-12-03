import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException, rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/logging/log_redact.dart';
import '../../models/site_config.dart';
import '../../models/vod.dart';
import '../bundled_runtime.dart';
import 'js_spider_script.dart';

typedef _NodeRuntime = ({String executable, Map<String, String> environment});

/// 从猫源错误响应里只取可读结论，不把完整 JSON / 堆栈 / 带凭据地址抛给上层。
String nodeCatErrorDetail(String body, String error) {
  var detail = error.trim();
  final text = body.trim();
  if (text.isNotEmpty) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        for (final key in const ['error', 'message', 'msg', 'detail']) {
          final value = decoded[key];
          if (value is String && value.trim().isNotEmpty) {
            detail = value.trim();
            break;
          }
        }
      }
    } catch (_) {
      // 非 JSON 文本通常就是远端返回的一句话。
      if (detail.isEmpty) detail = text;
    }
  }
  if (detail.isEmpty) return '';
  if (RegExp(r'^https?://', caseSensitive: false).hasMatch(detail)) {
    return redactUrl(detail);
  }
  final withoutUserInfo = detail.replaceAllMapped(
    RegExp(r'(https?://)[^/@\s]+@', caseSensitive: false),
    (match) => '${match.group(1)}<redacted>@',
  );
  return errorBrief(withoutUserInfo);
}

/// CatVodOpen `dist/index.js` 的 Node.js 宿主。
///
/// 这类 `.js.md5` 并不是 QuickJS 蜘蛛，而是一个完整的 Node 服务包。这里把它
/// 交给随包 Node，通过 stdio JSON 协议调用 bundle 内的 Fastify `inject()`，
/// 不监听本地端口，也不把账号密码写进订阅配置。
///
/// Windows / macOS 使用随包 Node；普通 Android（ARM64 / Android 10+）使用 APK
/// 内解压到 nativeLibraryDir 的 Node 启动器；TV 包不包含该运行时。
class NodeCatVodService {
  NodeCatVodService._({required this.rootOverride, required this.nodeOverride});

  static const _androidChannel = MethodChannel('com.kniephos.kniephos/node');

  static final NodeCatVodService shared = NodeCatVodService._(
    rootOverride: null,
    nodeOverride: null,
  );

  @visibleForTesting
  NodeCatVodService.forTesting({required Directory root, required String node})
    : rootOverride = root,
      nodeOverride = node;

  final Directory? rootOverride;
  final String? nodeOverride;
  final Map<String, _NodeCatProcess> _processes = {};
  final Map<String, Future<_NodeCatProcess>> _starting = {};
  Future<Directory>? _rootFuture;
  Future<File>? _runnerFuture;

  /// 下载并校验猫源脚本，启动 Node 后读取其完整 `/config`。
  Future<String> loadConfig(String md5Url) async {
    final uri = Uri.tryParse(md5Url.trim());
    if (uri == null || !RegExp(r'^https?://').hasMatch(md5Url.trim())) {
      throw SourceException('猫源地址必须是 http(s) 的 .js.md5 地址');
    }
    final expected = await _download(md5Url.trim());
    final checksum = RegExp(r'[0-9a-fA-F]{32}').firstMatch(expected)?.group(0);
    if (checksum == null) {
      throw SourceException('猫源 .md5 返回的不是 32 位校验摘要');
    }
    final scriptUrl = _scriptUrlOf(md5Url.trim());
    final source = await _download(scriptUrl);
    final actual = crypto.md5.convert(utf8.encode(source)).toString();
    if (actual.toLowerCase() != checksum.toLowerCase()) {
      throw SourceException('猫源 JS 与 .md5 校验不一致，已停止加载');
    }
    validateCatVodScript(source, scriptUrl);

    final id = crypto.md5.convert(utf8.encode(scriptUrl)).toString();
    final root = await _root();
    final scriptFile = File(p.join(root.path, '$id.js'));
    await scriptFile.writeAsString(source, flush: true);
    final existing = _processes[id] ?? await _starting[id];
    if (existing != null && existing.sourceHash != actual) {
      await existing.close();
      _processes.remove(id);
    }
    final process = await _ensureProcess(id);
    final reply = await process.request({'op': 'config'});
    final decoded = jsonDecode(reply.body);
    if (decoded is! Map) {
      throw SourceException('猫源 Node 服务返回的配置格式无效');
    }
    return const JsonEncoder.withIndent('  ')
        .convert(_rewriteConfig(Map<String, dynamic>.from(decoded), id));
  }

  Future<String> invoke(
    SourceBean site,
    String action,
    List<dynamic> args,
  ) async {
    final uri = Uri.tryParse(site.api);
    if (uri == null || uri.scheme != 'nodecat') {
      throw SourceException('猫源站点地址无效，请重新导入订阅');
    }
    final id = uri.host;
    if (id.isEmpty || !uri.path.startsWith('/spider/')) {
      throw SourceException('猫源站点地址无效，请重新导入订阅');
    }
    final process = await _ensureProcess(id);
    final reply = await process.request({
      'op': 'invoke',
      'path': uri.path,
      'body': _bodyFor(action, args),
    });
    return reply.body;
  }

  /// 关闭由该服务启动的 Node 进程（主要用于测试和应用退出）。
  Future<void> dispose() async {
    final processes = List<_NodeCatProcess>.from(_processes.values);
    _processes.clear();
    for (final process in processes) {
      await process.close();
    }
  }

  Map<String, dynamic> _bodyFor(String action, List<dynamic> args) {
    String str(int i) => i < args.length ? '${args[i]}' : '';
    switch (action) {
      case 'home':
        return const {};
      case 'category':
        final filters = args.length > 3 && args[3] is Map
            ? Map<String, dynamic>.from(args[3] as Map)
            : <String, dynamic>{};
        return {
          'id': str(0),
          'tid': str(0),
          'pg': str(1),
          'page': str(1),
          'filters': filters,
          'extend': filters,
        };
      case 'detail':
        return {'id': str(0), 'vid': str(0)};
      case 'search':
        return {'wd': str(0), 'keyword': str(0), 'pg': str(2), 'page': str(2)};
      case 'play':
        return {
          'flag': str(0),
          'id': str(1),
          'vipFlags': args.length > 2 ? args[2] : const [],
        };
      case 'live':
        return {'url': str(0), 'id': str(0)};
      default:
        return {'args': args};
    }
  }

  Map<String, dynamic> _rewriteConfig(Map<String, dynamic> config, String id) {
    Map<String, dynamic> rewriteSection(dynamic value) {
      if (value is! Map) return <String, dynamic>{};
      final section = Map<String, dynamic>.from(value);
      final sites = section['sites'];
      if (sites is List) {
        section['sites'] = [
          for (final raw in sites)
            if (raw is Map)
              () {
                final site = Map<String, dynamic>.from(raw);
                final api = (site['api'] ?? '').toString();
                if (api.startsWith('/spider/')) {
                  site['api'] = 'nodecat://$id$api';
                }
                return site;
              }()
            else
              raw,
        ];
      }
      return section;
    }

    final out = Map<String, dynamic>.from(config);
    for (final key in ['video', 'read', 'comic', 'music', 'pan']) {
      if (out[key] is Map) out[key] = rewriteSection(out[key]);
    }
    return out;
  }

  Future<Directory> _root() async {
    final override = rootOverride;
    if (override != null) {
      override.createSync(recursive: true);
      return override;
    }
    final running = _rootFuture;
    if (running != null) return running;
    final task = () async {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, 'nodecat'))
        ..createSync(recursive: true);
      return dir;
    }();
    _rootFuture = task;
    return task;
  }

  Future<File> _runner() async {
    final running = _runnerFuture;
    if (running != null) return running;
    final task = () async {
      final root = await _root();
      final file = File(p.join(root.path, 'catvod_runner.mjs'));
      final source = await rootBundle.loadString(
        'assets/node_runner/catvod_runner.mjs',
      );
      await file.writeAsString(source, flush: true);
      return file;
    }();
    _runnerFuture = task;
    return task;
  }

  Future<_NodeCatProcess> _ensureProcess(String id) async {
    final ready = _processes[id];
    if (ready != null) return ready;
    final starting = _starting[id];
    if (starting != null) return starting;
    final task = _start(id);
    _starting[id] = task;
    try {
      final process = await task;
      _processes[id] = process;
      return process;
    } finally {
      _starting.remove(id);
    }
  }

  Future<_NodeCatProcess> _start(String id) async {
    final root = await _root();
    final script = File(p.join(root.path, '$id.js'));
    if (!script.existsSync()) {
      throw SourceException('猫源脚本缓存不存在，请重新导入订阅');
    }
    final runner = await _runner();
    final runtime = await _nodeRuntime();
    final data = Directory(p.join(root.path, 'data_$id'))
      ..createSync(recursive: true);
    final process = await _NodeCatProcess.start(
      node: runtime.executable,
      runner: runner.path,
      script: script.path,
      dataDir: data.path,
      environment: runtime.environment,
      sourceHash: crypto.md5
          .convert(utf8.encode(await script.readAsString()))
          .toString(),
    );
    process.onExit = () {
      _processes.remove(id);
    };
    return process;
  }

  Future<_NodeRuntime> _nodeRuntime() async {
    final override = nodeOverride;
    if (override != null && override.isNotEmpty) {
      return (executable: override, environment: const <String, String>{});
    }
    if (Platform.isAndroid) {
      try {
        final reply = await _androidChannel.invokeMapMethod<String, dynamic>(
          'nodeRuntime',
        );
        final executable = reply?['executable'] as String?;
        final libraryDir = reply?['libraryDir'] as String?;
        if (reply == null ||
            executable == null ||
            executable.isEmpty ||
            libraryDir == null ||
            libraryDir.isEmpty) {
          throw SourceException('安卓 Node 猫源运行库不可用，请更新或重装 APK');
        }
        return (
          executable: executable,
          environment: {'LD_LIBRARY_PATH': libraryDir},
        );
      } on PlatformException catch (e) {
        throw SourceException(e.message ?? '安卓 Node 猫源运行库不可用，请更新或重装 APK');
      } on MissingPluginException {
        throw SourceException('当前 APK 未包含安卓 Node 猫源支持，请更新或重装');
      }
    }
    final bundled = BundledRuntime.locate('node');
    if (bundled != null) {
      for (final name in ['node.exe', 'bin/node.exe', 'node', 'bin/node']) {
        final file = File(p.join(bundled.path, name));
        if (file.existsSync()) {
          return (executable: file.path, environment: const <String, String>{});
        }
      }
    }
    for (final candidate in [
      if (Platform.isMacOS) '/opt/homebrew/bin/node',
      if (Platform.isMacOS) '/usr/local/bin/node',
      if (Platform.isLinux) '/usr/bin/node',
      'node',
    ]) {
      if (await _probeNode(candidate)) {
        return (executable: candidate, environment: const <String, String>{});
      }
    }
    throw SourceException(
      '猫源需要 Node.js 运行时。Windows / macOS 正式包应自带 runtime/node；'
      '其他平台请先安装 Node.js 18 或更高版本',
    );
  }

  Future<bool> _probeNode(String executable) async {
    try {
      final result = await Process.run(executable, const [
        '--version',
      ]).timeout(const Duration(seconds: 5));
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<String> _download(String url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..badCertificateCallback = (certificate, host, port) => false;
    try {
      var current = Uri.parse(url);
      String? auth;
      final original = current;
      if (original.userInfo.isNotEmpty) {
        auth =
            'Basic ${base64.encode(utf8.encode(Uri.decodeComponent(original.userInfo)))}';
      }
      for (var hop = 0; hop < 5; hop++) {
        final request = await client
            .getUrl(current)
            .timeout(const Duration(seconds: 25));
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, 'okhttp/4.12.0');
        if (auth != null && current.host == original.host) {
          request.headers.set(HttpHeaders.authorizationHeader, auth);
        }
        final response = await request.close().timeout(
          const Duration(seconds: 30),
        );
        if (response.statusCode >= 300 && response.statusCode < 400) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null || location.isEmpty) {
            throw SourceException('猫源下载返回了无效重定向');
          }
          current = current.resolve(location);
          continue;
        }
        if (response.statusCode != 200) {
          await response.drain<void>();
          throw SourceException('猫源下载失败（HTTP ${response.statusCode}）');
        }
        // Content-Type 仅由上游/CDN 声明，不能作为脚本格式依据。部分猫源会把
        // 完整的 Node bundle 以 image/jpeg 返回；只要后续 MD5 与内容校验通过，
        // 就应按实际字节加载，不能在这里误拒。
        final bytes = await response
            .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
            .timeout(const Duration(minutes: 2));
        return utf8.decode(bytes, allowMalformed: true);
      }
      throw SourceException('猫源下载重定向次数过多');
    } on SourceException {
      rethrow;
    } catch (e) {
      throw SourceException('猫源下载失败：${redactUrl('$e')}');
    } finally {
      client.close(force: true);
    }
  }

  String _scriptUrlOf(String md5Url) {
    final cut = md5Url.toLowerCase().lastIndexOf('.md5');
    if (cut < 0) throw SourceException('猫源地址不是 .js.md5');
    return md5Url.substring(0, cut) + md5Url.substring(cut + 4);
  }
}

class _NodeCatReply {
  const _NodeCatReply(this.body);
  final String body;
}

class _NodeCatProcess {
  _NodeCatProcess._(this.process, this.ready, this.stderr, this.sourceHash);

  final Process process;
  final Completer<void> ready;
  final StringBuffer stderr;
  final String sourceHash;
  final Map<int, Completer<_NodeCatReply>> _pending = {};
  int _seq = 0;
  void Function()? onExit;

  static Future<_NodeCatProcess> start({
    required String node,
    required String runner,
    required String script,
    required String dataDir,
    required Map<String, String> environment,
    required String sourceHash,
  }) async {
    final handle = _NodeCatProcess._(
      await Process.start(
        node,
        [runner, script, dataDir],
        workingDirectory: dataDir,
        environment: {
          ...environment,
          if (Platform.isAndroid) 'HOME': dataDir,
          if (Platform.isAndroid) 'TMPDIR': dataDir,
          'CATVOD_DISABLE_AUTOSTART': '1',
          'NODE_ENV': 'production',
          'HOST': '127.0.0.1',
        },
        includeParentEnvironment: true,
      ),
      Completer<void>(),
      StringBuffer(),
      sourceHash,
    );
    handle._listen();
    await handle.ready.future.timeout(
      const Duration(seconds: 90),
      onTimeout: () {
        handle.process.kill();
        throw SourceException('猫源 Node 服务启动超时${handle._errorTail()}');
      },
    );
    return handle;
  }

  void _listen() {
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            Map<String, dynamic>? message;
            try {
              final decoded = jsonDecode(line);
              if (decoded is Map) message = Map<String, dynamic>.from(decoded);
            } catch (_) {
              // bundle 的非 JSON 输出不应中断协议。
            }
            if (message == null) return;
            if (message['ready'] == true && !ready.isCompleted) {
              ready.complete();
              return;
            }
            final id = (message['id'] as num?)?.toInt();
            final pending = id == null ? null : _pending.remove(id);
            if (pending == null || pending.isCompleted) return;
            if (message['ok'] == true) {
              pending.complete(_NodeCatReply('${message['body'] ?? ''}'));
            } else {
              final status = message['status'];
              final body = '${message['body'] ?? ''}';
              final error = '${message['error'] ?? ''}';
              final detail = nodeCatErrorDetail(body, error);
              pending.completeError(
                SourceException(
                  '猫源 Node 服务调用失败'
                  '${status == null ? '' : '（HTTP $status）'}'
                  '${detail.isEmpty ? '' : '：$detail'}',
                ),
              );
            }
          },
          onError: (Object error) {
            _fail(error);
          },
        );
    process.stderr.transform(utf8.decoder).listen((chunk) {
      if (stderr.length < 16000) stderr.write(chunk);
    });
    process.exitCode.then((code) {
      _fail(StateError('猫源 Node 服务已退出（$code）'));
      onExit?.call();
    });
  }

  void _fail(Object error) {
    if (!ready.isCompleted) {
      ready.completeError(
        SourceException('猫源 Node 服务启动失败：$error${_errorTail()}'),
      );
    }
    final pending = List<Completer<_NodeCatReply>>.from(_pending.values);
    _pending.clear();
    for (final item in pending) {
      if (!item.isCompleted) {
        item.completeError(
          SourceException('猫源 Node 服务异常：$error${_errorTail()}'),
        );
      }
    }
  }

  String _errorTail() {
    final text = redactUrl(stderr.toString().trim());
    if (text.isEmpty) return '';
    return '：${text.length > 800 ? text.substring(text.length - 800) : text}';
  }

  Future<void> close() async {
    try {
      await request({'op': 'close'}).timeout(const Duration(seconds: 5));
      await process.exitCode.timeout(const Duration(seconds: 5));
    } catch (_) {
      process.kill();
      try {
        await process.exitCode.timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
  }

  Future<_NodeCatReply> request(Map<String, dynamic> payload) async {
    if (!ready.isCompleted) await ready.future;
    final id = ++_seq;
    final completer = Completer<_NodeCatReply>();
    _pending[id] = completer;
    try {
      process.stdin.writeln(jsonEncode({'id': id, ...payload}));
      return await completer.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () {
          _pending.remove(id);
          process.kill();
          throw SourceException('猫源 Node 服务调用超时');
        },
      );
    } finally {
      _pending.remove(id);
    }
  }
}
