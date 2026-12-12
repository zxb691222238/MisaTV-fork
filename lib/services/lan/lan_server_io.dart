import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../core/logging/app_log.dart';
import '../sync/sync_bundle.dart';
import 'flow_payload.dart';

/// 局域网同步服务：给同一网络的其他设备提供「同步包」与「一起看」房间。
///
/// 安全边界：
///   · 只监听 IPv4（`0.0.0.0`），不做公网映射；
///   · `/sync` 必须带配对码（[token]），否则 403；
///   · `/party` 必须带房间码，房间码只在房主界面上显示；
///   · 不做 CORS，网页无法跨站读取响应（配合 `/sync` 的配对码形成双重门槛）。
class LanServer {
  LanServer({
    required this.deviceName,
    required this.token,
    required this.snapshot,
    required this.apply,
    required this.onFlow,
    this.onFlowProgress,
    this.devicePlatform = _defaultPlatform,
  });

  static const int defaultPort = 9979;

  static String _defaultPlatform() => 'unknown';

  final String Function() deviceName;
  final String Function() token;
  final SyncBundle Function() snapshot;
  final Future<SyncMergeReport> Function(SyncBundle) apply;

  /// 收到别的设备推来的流转时调用；返回 [FlowAck] 决定接受还是拒绝。
  ///
  /// [remoteHost] 是这次请求的来源地址：接收方退出播放后用它把进度回传回来。
  final Future<FlowAck> Function(FlowPayload payload, String remoteHost) onFlow;

  /// 收到接收方回传的播放进度（退出播放 / 播完时）。
  final Future<void> Function(FlowProgress progress)? onFlowProgress;

  /// 平台标识（`windows` / `android` / `macos` …），供对端列表展示。
  final String Function() devicePlatform;

  /// 「一起看」房间（同一进程的房主直接读写这个对象）。

  HttpServer? _server;
  int _port = 0;
  int _lastSyncAt = 0;

  bool get running => _server != null;
  int get port => _port;
  int get lastSyncAt => _lastSyncAt;

  /// 启动服务；[port] 为 0 或端口被占用时只尝试默认端口并回落到临时端口。
  Future<int> start({int port = defaultPort}) async {
    final existing = _server;
    if (existing != null) return _port;
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    } on SocketException {
      server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    _server = server;
    _port = server.port;
    server.listen(
      _handle,
      onError: (Object e) {
        AppLog.w('lan', '局域网服务连接异常：$e');
      },
    );
    AppLog.i('lan', '局域网同步服务已启动：0.0.0.0:$_port');
    return _port;
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    _port = 0;
    if (server != null) {
      await server.close(force: true);
      AppLog.i('lan', '局域网同步服务已停止');
    }
  }

  /// 本机的局域网 IPv4 地址（用于界面展示与手动添加，不含回环）。
  ///
  /// Windows 上经常同时有 Hyper-V / VMware / WSL / VPN 虚拟网卡，直接取
  /// `interfaces.first` 可能给出一个对方根本连不上的地址。这里过滤明显的
  /// 虚拟网卡，并把 192.168 / 10 / 172.16-31 的家庭/办公网段排在前面。
  Future<List<String>> lanAddresses() async {
    final entries = <(String, String)>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final item in interfaces) {
        if (RegExp(
          r'vEthernet|VMware|VirtualBox|Hyper-V|WSL|Docker|Tailscale|ZeroTier',
          caseSensitive: false,
        ).hasMatch(item.name)) {
          continue;
        }
        for (final address in item.addresses) {
          if (address.isLoopback) continue;
          entries.add((item.name, address.address));
        }
      }
    } catch (_) {
      // 拿不到网卡列表时只展示 127.0.0.1。
    }
    int score(String ip) {
      if (ip.startsWith('192.168.')) return 0;
      if (ip.startsWith('10.')) return 1;
      if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) return 2;
      if (ip.startsWith('169.254.')) return 4;
      return 3;
    }

    entries.sort((a, b) {
      final byScore = score(a.$2).compareTo(score(b.$2));
      if (byScore != 0) return byScore;
      return a.$2.compareTo(b.$2);
    });
    final out = <String>[];
    for (final entry in entries) {
      if (!out.contains(entry.$2)) out.add(entry.$2);
    }
    if (out.isEmpty) out.add('127.0.0.1');
    return out;
  }

  Future<void> _handle(HttpRequest request) async {
    final res = request.response;
    final path = request.uri.path;
    try {
      if (request.method != 'GET' && request.method != 'POST') {
        return await _json(res, 405, {'error': 'method not allowed'});
      }
      if (path == '/ping') {
        return await _json(res, 200, {
          'app': 'MisaTV',
          'name': deviceName(),
          'schemaVersion': SyncBundle.schemaVersion,
          // 设备流转：对端据此判断是否可推送。
          'flow': true,
          // 一起看已改走 Syncplay（公网服务器），本机不再提供 /party。
          'party': false,
          'platform': devicePlatform(),
        });
      }
      if (path == '/flow') {
        // 设备流转：另一台设备把「正在播的这一集」推过来。
        //
        // 安全边界与 /sync 一致但更严格：
        //   · 只在局域网内可达（服务本身绑 0.0.0.0，不做公网映射）；
        //   · 必须能解析成合法 FlowPayload；
        //   · 由 [onFlow] 决定接受还是拒绝（界面上可弹出确认，或按设置自动接受）。
        if (request.method != 'POST') {
          return await _json(res, 405, {'error': 'flow 需要 POST'});
        }
        final body = await _readJson(request);
        if (body == null) {
          return await _json(res, 400, {'error': '流转数据无法解析'});
        }
        final payload = FlowPayload.fromJson(body);
        if (payload.url.trim().isEmpty || payload.vodName.trim().isEmpty) {
          return await _json(res, 400, {'error': '流转数据缺少 url 或片名'});
        }
        // 来源地址一定可达（多网卡时自己挑的「本机地址」反而可能连不上），
        // 接收方回传进度时直接用它。
        final remoteHost = request.connectionInfo?.remoteAddress.address ?? '';
        AppLog.i(
          'lan',
          '收到设备流转：来自 ${payload.fromDevice} ($remoteHost) '
              '《${payload.vodName}》第 ${payload.episodeIndex + 1} 集',
        );
        final ack = await onFlow(payload, remoteHost);
        AppLog.i(
          'lan',
          '设备流转应答：${ack.accepted ? '已接受' : '已拒绝'} ${ack.message}',
        );
        return await _json(res, ack.accepted ? 200 : 409, ack.toJson());
      }
      if (path == '/flow-progress') {
        // 接收方退出播放后把进度送回来：推送方的历史据此续上，否则永远停在
        // 推出去那一刻。安全边界与 /flow 一致（只在局域网可达，不带凭据）。
        if (request.method != 'POST') {
          return await _json(res, 405, {'error': '流转进度需要 POST'});
        }
        final body = await _readJson(request);
        if (body == null) {
          return await _json(res, 400, {'error': '流转进度无法解析'});
        }
        final progress = FlowProgress.fromJson(body);
        if (progress.vodName.trim().isEmpty) {
          return await _json(res, 400, {'error': '流转进度缺少片名'});
        }
        await onFlowProgress?.call(progress);
        return await _json(res, 200, {'accepted': true});
      }
      if (path == '/sync') {
        if (token().isNotEmpty && !_tokenMatches(request)) {
          return await _json(res, 403, {'error': '配对码不正确'});
        }
        if (request.method == 'GET') {
          return await _json(res, 200, snapshot().toJson());
        }
        final body = await _readJson(request);
        if (body == null) {
          return await _json(res, 400, {'error': '同步包无法解析'});
        }
        final bundle = SyncBundle.fromJson(body);
        final report = await apply(bundle);
        _lastSyncAt = DateTime.now().millisecondsSinceEpoch;
        return await _json(res, 200, {
          'ok': true,
          'report': {
            'device': bundle.deviceName,
            'history': report.historyAccepted,
            'favorites': report.favoritesChanged,
            'skips': report.skipsChanged,
            'profileNames': report.profileNamesChanged,
          },
          'bundle': snapshot().toJson(),
        });
      }
      // 一起看已改走 Syncplay 公共服务器，本机不再提供 /party：
      // 局域网房间模型（PartyRoom）随之删除，少一个暴露面。
      return await _json(res, 404, {'error': 'not found'});
    } catch (e) {
      AppLog.w('lan', '处理 ${request.method} $path 失败', e);
      return await _json(res, 500, {'error': '$e'});
    }
  }

  bool _tokenMatches(HttpRequest request) {
    final provided =
        (request.uri.queryParameters['token'] ??
                request.headers.value('x-sync-token') ??
                '')
            .trim();
    final expected = token().trim();
    if (provided.length != expected.length) return false;
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected.codeUnitAt(i) ^ provided.codeUnitAt(i);
    }
    return diff == 0;
  }

  Future<Map<String, dynamic>?> _readJson(HttpRequest request) async {
    const maxBytes = 4 * 1024 * 1024;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
      if (builder.length > maxBytes) return null;
    }
    if (builder.isEmpty) return null;
    try {
      final decoded = jsonDecode(utf8.decode(builder.takeBytes()));
      if (decoded is! Map) return null;
      return Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> _json(
    HttpResponse res,
    int status,
    Map<String, dynamic> body,
  ) async {
    res.statusCode = status;
    res.headers.contentType = ContentType(
      'application',
      'json',
      charset: 'utf-8',
    );
    res.headers.set('Cache-Control', 'no-store');
    final bytes = utf8.encode(jsonEncode(body));
    res.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }
}

/// 局域网客户端（观众 / 对端设备）。直连，不走系统代理。
/// 归一对方设备地址：允许只填 `192.168.1.5:9979` 或带尾部斜杠。
///
/// 局域网同步与流转共用；一起看改走 Syncplay 后仍然需要它。
String normalizeLanBase(String raw) {
  var text = raw.trim();
  if (text.isEmpty) return '';
  if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(text)) {
    text = 'http://$text';
  }
  while (text.endsWith('/')) {
    text = text.substring(0, text.length - 1);
  }
  return text;
}

class LanClient {
  LanClient._();

  static Future<Map<String, dynamic>> getJson(
    String url, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(timeout);
      final text = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(text);
      if (decoded is! Map) throw StateError('应答不是 JSON 对象');
      return Map<String, dynamic>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }

  static Future<Map<String, dynamic>> postJson(
    String url,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final req = await client.postUrl(Uri.parse(url));
      req.headers.contentType = ContentType.json;
      final bytes = utf8.encode(jsonEncode(body));
      req.contentLength = bytes.length;
      req.add(bytes);
      final res = await req.close().timeout(timeout);
      final text = await res.transform(utf8.decoder).join();
      final decoded = jsonDecode(text);
      if (decoded is! Map) throw StateError('应答不是 JSON 对象');
      return Map<String, dynamic>.from(decoded);
    } finally {
      client.close(force: true);
    }
  }
}
