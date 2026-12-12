import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../core/logging/app_log.dart';

/// 局域网里一台可被流转的设备。
class LanDevice {
  const LanDevice({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.platform,
    required this.lastSeenAt,
  });

  /// 稳定标识（设备首次启动时生成并持久化），用于去重。
  final String id;
  final String name;

  /// 对方 HTTP 服务的地址（LanServer 的 `/flow` 就挂在上面）。
  final String host;
  final int port;

  /// `windows` / `android` / `macos` / `linux` / `web`。
  final String platform;
  final DateTime lastSeenAt;

  String get baseUrl => 'http://$host:$port';

  LanDevice copyWith({DateTime? lastSeenAt}) => LanDevice(
    id: id,
    name: name,
    host: host,
    port: port,
    platform: platform,
    lastSeenAt: lastSeenAt ?? this.lastSeenAt,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'port': port,
    'platform': platform,
  };

  @override
  String toString() => '$name($platform) $host:$port';
}

/// UDP 广播发现：让同一局域网内的 MisaTV 互相看见。
///
/// 设计取舍：
///   · 用 UDP 广播而不是 mDNS —— 不引入额外依赖，安卓/iOS 的 NSD 实现差异大；
///   · 广播内容只含 `id/name/port/platform`，**不带任何凭据**，同一网段任何人都能收到；
///     真正的流转请求走 HTTP `/flow`，由对端决定是否接受；
///   · 只做单向「我在这里」的公告 + 被动收集，不需要应答包：省一次往返，
///     且设备数量多时不会产生广播风暴（每 [announceInterval] 一次）。
class LanDiscovery {
  LanDiscovery({required this.deviceId, required this.deviceName});

  /// 固定端口：所有设备都往这个端口广播 / 监听，才能互相收到。
  static const int discoveryPort = 9981;

  static const Duration announceInterval = Duration(seconds: 5);

  /// 超过这个时间没收到公告就从列表里剔除（容忍丢几个广播包）。
  static const Duration deviceTtl = Duration(seconds: 18);

  final String deviceId;
  final String Function() deviceName;
  RawDatagramSocket? _socket;
  Timer? _timer;
  final Map<String, LanDevice> _devices = {};
  final StreamController<List<LanDevice>> _controller =
      StreamController<List<LanDevice>>.broadcast();

  /// 各网卡的 /24 定向广播地址。
  ///
  /// Windows 上同时存在 Hyper-V / VPN / 虚拟网卡时，发往 255.255.255.255 的包
  /// 可能只从默认路由那块网卡出去，真实局域网那块收不到 —— 表现就是
  /// 「另一台设备怎么都搜不到」。这里额外向每块网卡所在 /24 的广播地址各发一份。
  final List<InternetAddress> _broadcastTargets = [];

  /// 打开面板后的头几次补发：丢一个包就要再等 5 秒，面板会一直转圈。
  final List<Timer> _burst = [];

  /// 本机 HTTP 端口（LanServer 启动后设置；为 0 时不公告）。
  int localPort = 0;

  /// 平台标识，供对端在列表里展示图标。
  String platform = 'unknown';

  bool get running => _socket != null;

  /// 当前已知设备（按最近见到时间排序，自己排除在外）。
  List<LanDevice> get devices {
    final now = DateTime.now();
    final alive =
        _devices.values
            .where((d) => now.difference(d.lastSeenAt) < deviceTtl)
            .toList()
          ..sort((a, b) => b.lastSeenAt.compareTo(a.lastSeenAt));
    return alive;
  }

  /// 设备列表变化时推送（界面订阅它刷新）。
  Stream<List<LanDevice>> get changes => _controller.stream;

  /// 是否处于「主动寻找」模式（用户打开了流转面板）。
  ///
  /// 区分两种运行态：
  ///   · **被动就绪**（[listenOnly]）：只监听别人的 probe 并应答，不广播。
  ///     应用启动后只要有局域网服务就进入这个状态，别的设备才找得到本机。
  ///   · **主动寻找**（[start]）：周期广播 probe，并在面板里列出发现的设备。
  bool _active = false;

  bool get active => _active;

  /// 进入被动监听：**只应答** probe，不广播。
  ///
  /// [active] 表示「用户打开了流转面板，正在主动寻找设备」。它必须保持 false：
  /// 被动就绪只是让本机能被别人找到，不该向外发任何包。
  ///
  /// 这里不能顺便起 [probeNow] 定时器 —— 那会把被动就绪变成常驻广播
  /// （旧实现的缺陷：应用一启动就每 5 秒往 255.255.255.255 发包，
  /// 与注释和 README 里「本机点流转前不会有任何外发流量」相反）。
  Future<bool> listenOnly() async {
    if (_socket != null) return true;
    return _openSocket();
  }

  Future<bool> _openSocket() async {
    if (_socket != null) return true;
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
        reusePort: false,
      );
      socket.broadcastEnabled = true;
      socket.listen(
        _onEvent,
        onError: (Object e) {
          AppLog.w('lan', '设备发现监听异常：$e');
        },
      );
      _socket = socket;
      unawaited(_WifiMulticastLock.acquire());
      unawaited(_refreshBroadcastTargets());
      return true;
    } catch (e) {
      AppLog.w('lan', '设备发现启动失败：$e');
      return false;
    }
  }

  /// 缓存各网卡的 /24 广播地址（用于 `probeNow` 定向发送）。
  Future<void> _refreshBroadcastTargets() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      final next = <String>{};
      for (final item in interfaces) {
        for (final address in item.addresses) {
          if (address.isLoopback) continue;
          final parts = address.address.split('.');
          if (parts.length != 4) continue;
          next.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
        }
      }
      _broadcastTargets
        ..clear()
        ..addAll(next.map(InternetAddress.new));
    } catch (_) {
      // 拿不到网卡列表时只用 255.255.255.255。
    }
  }

  Future<void> start() async {
    // ★ 不能在这里 `if (_socket != null) return;`：
    //   应用启动时 main 已经调用 listenOnly() 占住了 9981（为了能被别人找到），
    //   用户再打开流转面板时 start() 会因为 socket 已存在直接返回，
    //   既不建定时器也不发 probe —— 面板永远「搜索中」。
    //   socket 复用，但主动寻找状态必须重新建立。
    final opened = await _openSocket();
    if (!opened) return;
    await _refreshBroadcastTargets();
    _timer?.cancel();
    _active = true;
    _timer = Timer.periodic(announceInterval, (_) => probeNow());
    probeNow();
    // 头两次补发：UDP 丢一个包就要再等 5 秒，面板会一直转圈。
    for (final timer in _burst) {
      timer.cancel();
    }
    _burst
      ..clear()
      ..addAll([
        Timer(const Duration(milliseconds: 800), () {
          if (_active) probeNow();
        }),
        Timer(const Duration(seconds: 2), () {
          if (_active) probeNow();
        }),
      ]);
    AppLog.i('lan', '设备发现已启动（主动寻找，UDP $discoveryPort）');
  }

  /// 结束「主动寻找」：停止广播与设备列表刷新，但**保留 socket**。
  ///
  /// 保留是为了继续被动应答别人的 probe —— 否则本机在别人眼里就消失了。
  /// 真正关闭 socket 见 [close]。
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    for (final timer in _burst) {
      timer.cancel();
    }
    _burst.clear();
    _active = false;
    _devices.clear();
    AppLog.i('lan', '设备发现已转为被动监听');
  }

  /// 彻底关闭（应用退出时调用）。
  Future<void> close() async {
    await stop();
    await _WifiMulticastLock.release();
    _socket?.close();
    _socket = null;
    AppLog.i('lan', '设备发现已关闭');
  }

  void dispose() {
    unawaited(close());
    unawaited(_controller.close());
  }

  /// 主动清掉某台设备（流转成功后从列表移除也可以，但通常保留更方便）。
  void forget(String id) {
    if (_devices.remove(id) != null) _emit();
  }

  /// 应答别人的「谁在？」探测。
  ///
  /// 流转是一次性操作：推送方点开面板时才广播 probe，接收方**只在被问到时**
  /// 回一条 announce。这样接收端不需要常驻广播，也能被找到。
  void _replyToProbe(Datagram probe) {
    final socket = _socket;
    if (socket == null || localPort <= 0) return;
    try {
      final payload = utf8.encode(
        jsonEncode({
          'app': 'MisaTV',
          'kind': 'flow-announce',
          'id': deviceId,
          'name': deviceName(),
          'port': localPort,
          'platform': platform,
        }),
      );
      // 只回给问的人，不做周期广播，避免打扰同网段其它设备。
      socket.send(payload, probe.address, discoveryPort);
      // 再补一份到对方所在 /24 的广播地址：单播回包在多网卡 / 防火墙场景下
      // 偶尔会被丢掉，而推送方的 socket 绑的是 anyIPv4，广播包同样能收到。
      final parts = probe.address.address.split('.');
      if (parts.length == 4) {
        try {
          socket.send(
            payload,
            InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'),
            discoveryPort,
          );
        } catch (_) {
          // 补发失败无所谓，单播那一份已经发过了。
        }
      }
    } catch (_) {
      // 单次应答失败无所谓，下次 probe 还会有机会。
    }
  }

  /// 主动广播一次「谁在？」（推送方打开面板时调用）。
  void probeNow() {
    final socket = _socket;
    if (socket == null) return;
    try {
      final payload = utf8.encode(
        jsonEncode({'app': 'MisaTV', 'kind': 'flow-probe', 'id': deviceId}),
      );
      // 先发限播地址，再逐个网卡发 /24 定向广播：多网卡机器上两者覆盖的
      // 出口不一定相同，只发 255.255.255.255 经常从虚拟网卡出去。
      final targets = <InternetAddress>[
        InternetAddress('255.255.255.255'),
        ..._broadcastTargets,
      ];
      for (final target in targets) {
        try {
          socket.send(payload, target, discoveryPort);
        } catch (_) {
          // 单块网卡发不出去不影响其它网卡。
        }
      }
    } catch (e) {
      AppLog.w('lan', '设备探测发送失败：$e');
    }
  }

  void _onEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    // 一次 read 事件可能对应多个已经排队的 UDP 包（多台设备同时应答）。
    // 只 receive() 一次会把后面的包留到下一次事件，弱网下容易表现为
    // 「只能搜到一台 / 偶尔搜不到」。
    while (true) {
      final datagram = _socket?.receive();
      if (datagram == null) break;
      _onDatagram(datagram);
    }
  }

  void _onDatagram(Datagram datagram) {
    try {
      final text = utf8.decode(datagram.data);
      final decoded = jsonDecode(text);
      if (decoded is! Map) return;
      if (decoded['app'] != 'MisaTV') return;
      final kind = (decoded['kind'] ?? '').toString();
      if (kind == 'flow-probe') {
        // 别人在找设备：回一条 announce 给对方（不广播）。
        // 自己发的 probe 也会收到，忽略即可。
        if ((decoded['id'] ?? '').toString() != deviceId) {
          _replyToProbe(datagram);
        }
        return;
      }
      if (kind != 'flow-announce') return;
      final id = (decoded['id'] ?? '').toString();
      // 忽略自己的广播（同一台机器也可能收到自己的包）。
      if (id.isEmpty || id == deviceId) return;
      final port = (decoded['port'] as num?)?.toInt() ?? 0;
      if (port <= 0) return;
      final device = LanDevice(
        id: id,
        name: (decoded['name'] ?? 'MisaTV').toString(),
        // 用数据报来源地址而不是包里的字段：更可信，也避免伪造。
        host: datagram.address.address,
        port: port,
        platform: (decoded['platform'] ?? 'unknown').toString(),
        lastSeenAt: DateTime.now(),
      );
      final known = _devices[id];
      _devices[id] = device;
      // 只在「新设备」或「地址/端口变了」时通知界面，避免每 5 秒刷一次。
      if (known == null ||
          known.host != device.host ||
          known.port != device.port ||
          known.name != device.name) {
        _emit();
      }
    } catch (_) {
      // 非本应用的广播包，忽略。
    }
  }

  void _emit() {
    if (_controller.isClosed) return;
    _controller.add(devices);
  }
}

/// 安卓的 Wi-Fi 省电会过滤广播 / 组播 UDP：没有 MulticastLock 时，别的设备
/// 发来的 `flow-probe` 经常收不到，表现就是「Windows 找不到安卓」。
/// 其他平台是空实现；原生侧见 `MainActivity.kt` 的 WIFI_CHANNEL。
class _WifiMulticastLock {
  static const MethodChannel _channel = MethodChannel(
    'com.kniephos.kniephos/wifi',
  );
  static bool _held = false;

  static Future<void> acquire() async {
    if (!Platform.isAndroid || _held) return;
    try {
      await _channel.invokeMethod<void>('acquireMulticastLock');
      _held = true;
      AppLog.i('lan', '已持有组播锁（安卓广播发现）');
    } catch (e) {
      AppLog.w('lan', '申请组播锁失败，可能收不到局域网广播：$e');
    }
  }

  static Future<void> release() async {
    if (!Platform.isAndroid || !_held) return;
    _held = false;
    try {
      await _channel.invokeMethod<void>('releaseMulticastLock');
    } catch (_) {
      // 释放失败随系统回收，不影响使用。
    }
  }
}
