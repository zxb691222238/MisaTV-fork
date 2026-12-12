import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Syncplay 客户端：连公共服务器、进房间、收发播放状态。
///
/// 协议：https://syncplay.pl/about/protocol/
///
/// 只实现一起看需要的子集：Hello / State / Set。
///
/// **必须用 RawSocket，不能用 Socket。** STARTTLS 要求把已连接的 socket
/// 连同它的订阅一起交给 RawSecureSocket.secure（见 _upgradeTls 注释）；
/// 高层 Socket 没有暴露订阅，secure() 内部会 detach，握手期间无人消费字节，
/// 服务器发完 ServerHello 等不到回应就断连。
class SyncplayException implements Exception {
  const SyncplayException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 一起看服务依赖的最小传输面。
///
/// 抽出接口是为了能脱离真实 socket 做单测（`flutter test` 里 RawSocket 与
/// 本地假服务器配合不稳定），生产实现只有 [SyncplayClient]。
abstract class SyncplayTransport {
  Stream<SyncplayRoomEvent> get roomEvents;
  Stream<SyncplayRemoteState> get stateEvents;
  Stream<String> get errors;
  Stream<SyncplayChatMessage> get chatEvents;
  Stream<List<String>> get rosterEvents;

  /// 服务器实际分配给我们的用户名。
  ///
  /// 官方服务器会把用户名截断到 16 个字符，重名时还会改名；不采用它的话
  /// 「自己被移出房间」「自己的状态回显」都认不出来。
  String? get assignedUsername;

  Future<void> connect({required bool enableTls});
  Future<void> joinRoom({required String room, required String username});
  Future<void> setFile({
    required String name,
    double duration = 0,
    int size = 0,
    bool force = false,
  });
  Future<void> sendChat(String message);
  Future<void> requestList();
  Future<void> publish({
    required double position,
    required bool paused,
    bool force = false,
  });
  Future<void> disconnect();
}

/// 服务器「忽略在途状态」计数与延迟时间戳的回执跟踪（纯逻辑，便于单测）。
///
/// **不回执会被踢**：官方服务器在强制下发状态（进房、换房、有人拖动）时把
/// `ignoringOnTheFly.server` 计数 +1，并要求客户端在下一条 State 里原样回执。
/// 计数没清零之前服务器完全忽略我们的 State，`_lastUpdatedOn` 不再刷新，
/// 约 12.5 秒（`PROTOCOL_TIMEOUT`）后就把我们移出房间并断开连接 ——
/// 表现就是「进房后过一会就被踢出去」。
///
/// 同时回显服务器给的 `latencyCalculation`：服务器用它算前向延迟，
/// 不回显的话它一直按 0 外推，观众会慢半拍。
class SyncplayAckTracker {
  int _server = 0;
  double _latencyCalculation = 0;

  /// 收到服务器 State 时调用。
  void observe(Map<String, dynamic> state) {
    final ignoring = state['ignoringOnTheFly'];
    if (ignoring is Map) {
      final server = ignoring['server'];
      if (server is num) _server = server.toInt();
    }
    final ping = state['ping'];
    if (ping is Map) {
      final stamp = ping['latencyCalculation'];
      if (stamp is num) _latencyCalculation = stamp.toDouble();
    }
  }

  /// 要写进下一条 State 的回执；没有需要回执的内容时返回 null。
  Map<String, dynamic>? takeOutgoing() {
    if (_server == 0) return null;
    final out = <String, dynamic>{'server': _server};
    _server = 0;
    return out;
  }

  /// 服务器给的时间戳（取一次即清空）。
  double? takeLatencyCalculation() {
    final value = _latencyCalculation;
    _latencyCalculation = 0;
    return value == 0 ? null : value;
  }

  /// 断线重连后计数作废。
  void reset() {
    _server = 0;
    _latencyCalculation = 0;
  }
}

/// 构造要发给服务器的 `State` 报文（纯函数，便于单测）。
///
/// [ignoringOnTheFly] 是对服务器计数的回执（见 [SyncplayAckTracker]），
/// [latencyCalculation] 是服务器给的时间戳回显；两者没有内容时就不写进报文。
Map<String, dynamic> buildSyncplayState({
  required double position,
  required bool paused,
  required bool doSeek,
  required double clientLatencyCalculation,
  required double clientRtt,
  Map<String, dynamic>? ignoringOnTheFly,
  double? latencyCalculation,
}) {
  final ping = <String, dynamic>{
    'clientLatencyCalculation': clientLatencyCalculation,
    'clientRtt': clientRtt,
    'latencyCalculation': ?latencyCalculation,
  };
  return <String, dynamic>{
    'ping': ping,
    'playstate': {
      'position': position,
      'paused': paused,
      if (doSeek) 'doSeek': true,
    },
    'ignoringOnTheFly': ?ignoringOnTheFly,
  };
}

class SyncplayClient implements SyncplayTransport {
  SyncplayClient({required this.host, required this.port});

  final String host;
  final int port;

  static const double _rttWeight = 0.85;
  static const Duration _tlsTimeout = Duration(seconds: 15);

  RawSocket? _socket;
  RawSocket? _transport;
  StreamSubscription<RawSocketEvent>? _sub;
  bool _closed = false;
  String _buffer = '';
  Completer<void>? _tlsWaiter;
  Completer<void>? _helloWaiter;

  String? _username;
  String? _assignedUsername;
  String? _room;
  String? _fileName;
  final List<int> _writeQueue = [];
  final SyncplayAckTracker _ack = SyncplayAckTracker();

  double _clientRtt = 0;
  double _serverRtt = 0;
  double _avgRtt = 0;
  double _forwardDelay = 0;

  final _roomEvents = StreamController<SyncplayRoomEvent>.broadcast();
  final _stateEvents = StreamController<SyncplayRemoteState>.broadcast();
  final _errors = StreamController<String>.broadcast();
  final _chatEvents = StreamController<SyncplayChatMessage>.broadcast();
  final _rosterEvents = StreamController<List<String>>.broadcast();

  @override
  Stream<SyncplayRoomEvent> get roomEvents => _roomEvents.stream;
  @override
  Stream<SyncplayRemoteState> get stateEvents => _stateEvents.stream;
  @override
  Stream<String> get errors => _errors.stream;
  @override
  Stream<SyncplayChatMessage> get chatEvents => _chatEvents.stream;

  /// 房间成员列表（来自 `List` 应答；加入 / 离开事件另行补充）。
  @override
  Stream<List<String>> get rosterEvents => _rosterEvents.stream;

  bool get connected => !_closed && _socket != null;
  String? get username => _username;

  /// 服务器实际分配给我们的用户名（可能被截断或因重名被改名）。
  @override
  String? get assignedUsername => _assignedUsername;

  String? get room => _room;
  String? get fileName => _fileName;
  double get averageRtt => _avgRtt;

  @override
  Future<void> connect({required bool enableTls}) async {
    if (_closed) throw const SyncplayException('连接已关闭，请重新创建客户端');
    final RawSocket socket;
    try {
      socket = await RawSocket.connect(host, port, timeout: _tlsTimeout);
    } catch (e) {
      throw SyncplayException('连不上服务器：$e');
    }
    if (_closed) {
      _forceClose(socket);
      throw const SyncplayException('连接已被取消');
    }
    _socket = socket;
    _transport = socket;
    _installHandlers(socket);
    if (!enableTls) return;

    // STARTTLS：先明文请求，服务器回 {"TLS":{"startTLS":"true"}}
    // 后整条连接升级。实测官方端点回的是 "true"（不是文档易误会的 "ok"）。
    final waiter = Completer<void>();
    _tlsWaiter = waiter;
    await _sendRaw(socket, '{"TLS":{"startTLS":"send"}}');
    try {
      await waiter.future.timeout(_tlsTimeout);
    } on TimeoutException {
      _tlsWaiter = null;
      throw const SyncplayException('STARTTLS 超时，服务器可能不支持加密连接');
    }
    _tlsWaiter = null;
    if (_closed || _socket == null) {
      throw const SyncplayException('STARTTLS 期间连接被关闭');
    }
  }

  @override
  Future<void> joinRoom({
    required String room,
    required String username,
  }) async {
    _username = username;
    _room = room;
    final waiter = Completer<void>();
    _helloWaiter = waiter;
    await _send({
      'Hello': {
        'username': username,
        'room': {'name': room},
        'version': '1.7.0',
        'features': {
          'sharedPlaylists': false,
          'chat': true,
          'featureList': true,
          'readiness': true,
          'managedRooms': false,
        },
      },
    });
    try {
      // 服务器必须先认识我们，List / State / Chat 才会被接受。
      await waiter.future.timeout(const Duration(seconds: 12));
    } on TimeoutException {
      throw const SyncplayException('等待服务器 Hello 应答超时');
    } finally {
      if (identical(_helloWaiter, waiter)) _helloWaiter = null;
    }
  }

  /// 声明本房间当前放的文件。
  ///
  /// [name] 可能承载 PartyMedia 编码后的播放地址：协议没有 URL 字段，
  /// Set.file.name 是唯一会被原样转发给全房间的自由字符串。
  @override
  Future<void> setFile({
    required String name,
    double duration = 0,
    int size = 0,
    bool force = false,
  }) async {
    if (_room == null) return;
    if (_fileName == name && !force) return;
    _fileName = name;
    await _send({
      'Set': {
        'file': {'name': name, 'duration': duration, 'size': size},
      },
    });
  }

  /// 发送一条聊天消息。官方服务器 1.5+ 支持；房主 / 成员都可用。
  @override
  Future<void> sendChat(String message) async {
    final text = message.trim();
    if (text.isEmpty || !connected) return;
    await _send({'Chat': text});
  }

  /// 请求当前房间成员列表（服务器回 `List`）。
  @override
  Future<void> requestList() async {
    if (!connected) return;
    await _send({'List': null});
  }

  @override
  Future<void> publish({
    required double position,
    required bool paused,
    bool force = false,
  }) async {
    if (!connected) return;
    await _send({
      'State': buildSyncplayState(
        position: position,
        paused: paused,
        doSeek: force,
        clientLatencyCalculation:
            DateTime.now().millisecondsSinceEpoch / 1000.0,
        clientRtt: _clientRtt,
        // 不回执 ignoringOnTheFly 的话，服务器会一直忽略我们的 State，
        // 约 12.5 秒后把我们移出房间。
        ignoringOnTheFly: _ack.takeOutgoing(),
        latencyCalculation: _ack.takeLatencyCalculation(),
      ),
    });
  }

  @override
  Future<void> disconnect() async {
    if (_closed) return;
    _closed = true;
    final s = _socket;
    _socket = null;
    await _sub?.cancel();
    _sub = null;
    if (s != null) _forceClose(s);
    await _roomEvents.close();
    await _stateEvents.close();
    await _errors.close();
    await _chatEvents.close();
    await _rosterEvents.close();
  }

  void _installHandlers(RawSocket socket) {
    _sub = socket.listen(
      (event) {
        if (!identical(socket, _socket)) return;
        if (event == RawSocketEvent.write) {
          _flush(socket);
          return;
        }
        if (event == RawSocketEvent.readClosed ||
            event == RawSocketEvent.closed) {
          _fail('服务器断开了连接');
          return;
        }
        if (event != RawSocketEvent.read) return;
        while (true) {
          final data = socket.read();
          if (data == null || data.isEmpty) break;
          _buffer += utf8.decode(data, allowMalformed: true);
          _drainLines();
        }
      },
      onError: (Object e, StackTrace _) => _fail('连接出错：$e'),
      onDone: () => _fail('服务器断开了连接'),
    );
    socket.readEventsEnabled = true;
    _flush(socket);
  }

  void _flush(RawSocket socket) {
    if (!identical(socket, _socket)) return;
    while (_writeQueue.isNotEmpty) {
      final n = socket.write(_writeQueue);
      if (n <= 0) {
        socket.writeEventsEnabled = true;
        return;
      }
      _writeQueue.removeRange(0, n);
    }
    socket.writeEventsEnabled = false;
  }

  /// 协议用 CRLF 分行，跟着协议走比猜 JSON 大括号边界可靠。
  void _drainLines() {
    while (true) {
      final i = _buffer.indexOf('\r\n');
      if (i < 0) return;
      final line = _buffer.substring(0, i).trim();
      _buffer = _buffer.substring(i + 2);
      if (line.isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) _handle(decoded);
      } catch (e) {
        if (!_errors.isClosed) _errors.add('收到无法解析的消息：$e');
      }
    }
  }

  void _handle(Map<String, dynamic> json) {
    if (json.containsKey('TLS')) {
      final tls = json['TLS'];
      final verdict = tls is Map
          ? tls['startTLS']?.toString().toLowerCase()
          : null;
      final accepted = verdict == 'true' || verdict == 'ok' || verdict == 'yes';
      if (!accepted) {
        final w = _tlsWaiter;
        if (w != null && !w.isCompleted) {
          w.completeError(SyncplayException('服务器拒绝了 STARTTLS（回复：$verdict）'));
        }
        return;
      }
      unawaited(_upgradeTls());
      return;
    }

    if (json.containsKey('Hello')) {
      final helloWaiter = _helloWaiter;
      if (helloWaiter != null && !helloWaiter.isCompleted) {
        helloWaiter.complete();
      }
      final hello = json['Hello'];
      if (hello is Map) {
        final name = hello['username'];
        if (name is String && name.isNotEmpty) _assignedUsername = name;
        final roomMap = hello['room'];
        if (roomMap is Map && roomMap['name'] != null) {
          _room = roomMap['name'].toString();
        }
      }
      if (!_roomEvents.isClosed) {
        _roomEvents.add(
          SyncplayRoomEvent(
            kind: SyncplayRoomEventKind.joined,
            room: _room ?? '',
          ),
        );
      }
      unawaited(_setReady());
      unawaited(requestList());
      return;
    }

    if (json.containsKey('State')) {
      final state = json['State'];
      if (state is! Map) return;
      _ack.observe(Map<String, dynamic>.from(state));
      _updateRtt(state['ping']);
      final playstate = state['playstate'];
      if (playstate is Map && !_stateEvents.isClosed) {
        final raw = (playstate['position'] as num?)?.toDouble() ?? 0;
        final paused = playstate['paused'] == true;
        // 未暂停时把位置外推到「现在」：服务端时间戳到本地收到已经过去
        // 了一个前向延迟，不补会让观众一直慢半拍。
        _stateEvents.add(
          SyncplayRemoteState(
            position: paused ? raw : raw + _forwardDelay,
            paused: paused,
            doSeek: playstate['doSeek'] == true,
            setBy: (playstate['setBy'] ?? '').toString(),
            forwardDelay: _forwardDelay,
            rtt: _avgRtt,
          ),
        );
      }
      return;
    }

    if (json.containsKey('Set')) {
      final set = json['Set'];
      if (set is! Map) return;
      final users = set['user'];
      if (users is! Map) return;
      for (final entry in users.entries) {
        final detail = entry.value;
        if (detail is! Map) continue;
        // Set.user 可能包含其它房间的成员；只处理自己房间。
        final roomMap = detail['room'];
        final roomName = roomMap is Map
            ? (roomMap['name'] ?? '').toString()
            : '';
        if (roomName.isNotEmpty && _room != null && roomName != _room) {
          continue;
        }
        final event = detail['event'];
        if (event is Map && event.isNotEmpty && !_roomEvents.isClosed) {
          _roomEvents.add(
            SyncplayRoomEvent(
              kind: event.keys.first == 'joined'
                  ? SyncplayRoomEventKind.userJoined
                  : SyncplayRoomEventKind.userLeft,
              username: entry.key.toString(),
            ),
          );
        }
        final file = detail['file'];
        if (file is Map) {
          final name = (file['name'] ?? '').toString();
          if (name.isNotEmpty && name != _fileName && !_roomEvents.isClosed) {
            _fileName = name;
            _roomEvents.add(
              SyncplayRoomEvent(
                kind: SyncplayRoomEventKind.fileChanged,
                fileName: name,
                username: entry.key.toString(),
              ),
            );
          }
        }
      }
      return;
    }

    if (json.containsKey('Chat')) {
      final chat = json['Chat'];
      if (chat is Map) {
        final text = (chat['message'] ?? '').toString();
        if (text.isNotEmpty && !_chatEvents.isClosed) {
          _chatEvents.add(
            SyncplayChatMessage(
              username: (chat['username'] ?? '').toString(),
              message: text,
            ),
          );
        }
      } else if (chat is String && chat.isNotEmpty && !_chatEvents.isClosed) {
        // 少数服务端直接回字符串（没有 username），按系统消息处理。
        _chatEvents.add(SyncplayChatMessage(username: '', message: chat));
      }
      return;
    }

    if (json.containsKey('List')) {
      final list = json['List'];
      if (list is Map) {
        final room = list[_room];
        if (room is Map && !_rosterEvents.isClosed) {
          _rosterEvents.add([for (final name in room.keys) name.toString()]);
        }
      }
      return;
    }

    if (json.containsKey('Error') && !_errors.isClosed) {
      final err = json['Error'];
      final text = err is Map
          ? (err['message'] ?? '服务器返回错误').toString()
          : '服务器返回错误';
      final waiter = _helloWaiter;
      if (waiter != null && !waiter.isCompleted) {
        waiter.completeError(SyncplayException(text));
      }
      _errors.add(text);
    }
  }

  void _updateRtt(dynamic ping) {
    if (ping is! Map) return;
    final serverRtt = (ping['serverRtt'] as num?)?.toDouble() ?? 0;
    if (serverRtt >= 0) _serverRtt = serverRtt;
    final stamp = (ping['latencyCalculation'] as num?)?.toDouble();
    if (stamp == null) return;
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    final rtt = now - stamp;
    if (rtt < 0) return;
    _clientRtt = rtt;
    if (_avgRtt == 0) _avgRtt = rtt;
    _avgRtt = _avgRtt * _rttWeight + rtt * (1 - _rttWeight);
    _forwardDelay = _serverRtt < _clientRtt
        ? _avgRtt / 2 + (_clientRtt - _serverRtt)
        : _avgRtt / 2;
  }

  Future<void> _setReady() async {
    if (_room == null || _username == null) return;
    await _send({
      'Set': {
        'ready': {'isReady': true, 'manuallyInitiated': false},
      },
    });
  }

  /// 明文连接升级为 TLS。
  ///
  /// **订阅必须原样交给 RawSecureSocket.secure**：它接管同一个 socket 继续读
  /// 握手字节。先 cancel 会让 socket 停在无人消费的状态，服务器发完
  /// ServerHello 收不到回应就断连（实测 `Connection terminated during
  /// handshake`）；而高层 Socket 根本拿不到订阅，也只能走这条 RawSocket 路径。
  Future<void> _upgradeTls() async {
    final plain = _socket;
    final sub = _sub;
    if (plain == null || sub == null) return;
    _sub = null;
    _socket = null;
    try {
      final secure = await RawSecureSocket.secure(
        plain,
        subscription: sub,
        host: host,
      );
      if (!identical(plain, _transport)) {
        _forceClose(secure);
        return;
      }
      _socket = secure;
      _buffer = '';
      _installHandlers(secure);
      final w = _tlsWaiter;
      if (w != null && !w.isCompleted) w.complete();
    } catch (e) {
      _forceClose(plain);
      final w = _tlsWaiter;
      if (w != null && !w.isCompleted) {
        w.completeError(SyncplayException('TLS 握手失败：$e'));
      }
    }
  }

  Future<void> _send(Map<String, dynamic> message) async {
    final socket = _socket;
    if (socket == null || _closed) {
      throw const SyncplayException('尚未连接到服务器');
    }
    await _sendRaw(socket, jsonEncode(message));
  }

  Future<void> _sendRaw(RawSocket socket, String line) async {
    _writeQueue.addAll(utf8.encode('$line\r\n'));
    _flush(socket);
    // RawSocket 没有 flush()：写队列排空即视为已交给内核。
    if (_writeQueue.isNotEmpty) {
      socket.writeEventsEnabled = true;
    }
  }

  void _forceClose(RawSocket socket) {
    try {
      socket.shutdown(SocketDirection.both);
    } catch (_) {}
    try {
      socket.close();
    } catch (_) {}
  }

  void _fail(String reason) {
    if (_closed) return;
    _closed = true;
    final waiter = _helloWaiter;
    if (waiter != null && !waiter.isCompleted) {
      waiter.completeError(SyncplayException(reason));
    }
    if (!_errors.isClosed) _errors.add(reason);
    final s = _socket;
    _socket = null;
    if (s != null) _forceClose(s);
    unawaited(_roomEvents.close());
    unawaited(_stateEvents.close());
    unawaited(_errors.close());
    unawaited(_chatEvents.close());
    unawaited(_rosterEvents.close());
  }
}

enum SyncplayRoomEventKind { joined, userJoined, userLeft, fileChanged }

class SyncplayRoomEvent {
  const SyncplayRoomEvent({
    required this.kind,
    this.room = '',
    this.username = '',
    this.fileName = '',
  });

  final SyncplayRoomEventKind kind;
  final String room;
  final String username;
  final String fileName;
}

class SyncplayChatMessage {
  const SyncplayChatMessage({required this.username, required this.message});

  final String username;
  final String message;
}

class SyncplayRemoteState {
  const SyncplayRemoteState({
    required this.position,
    required this.paused,
    this.doSeek = false,
    this.setBy = '',
    this.forwardDelay = 0,
    this.rtt = 0,
  });

  final double position;
  final bool paused;
  final bool doSeek;
  final String setBy;
  final double forwardDelay;
  final double rtt;

  Duration get positionDuration =>
      Duration(milliseconds: (position * 1000).round());
}
