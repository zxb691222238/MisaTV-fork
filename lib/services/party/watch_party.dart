import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/logging/app_log.dart';
import 'party_invite.dart';
import 'party_media.dart';
import 'syncplay_client.dart';
import 'syncplay_endpoint.dart';

/// 一起看：通过 Syncplay 公共服务器跨网同步播放进度。
///
/// Syncplay 协议本身没有角色之分，同一个房间里的成员互相广播 State。
/// 但一起看需要「房主权威」的边界，所以本服务在上报策略上做了区分：
///   · 房主上报完整状态（进度 + 播放 / 暂停），观众跟随；
///   · 观众的**暂停 / 拖动**带 doSeek 上报，房主会跟随；
///   · 观众的**播放 / 取消播放**与日常心跳不带 doSeek，房主忽略。
/// hosting / joined 只表示「房间是谁建的」，不改变底层同步协议。
///
/// **资源不共享**：房间只同步「进度 + 片名」，观众必须自己也有能播的同一部片。
/// 网盘直链绑定房主的登录态，传过去放不了，UI 上会明确告知。
class WatchPartyService extends ChangeNotifier {
  WatchPartyService({required this.deviceName, this.transportFactory});

  final String Function() deviceName;

  /// 传输层工厂：生产环境用 [SyncplayClient]，单测可注入假实现。
  final SyncplayTransport Function(String host, int port)? transportFactory;

  SyncplayTransport? _client;
  StreamSubscription<SyncplayRoomEvent>? _roomSub;
  StreamSubscription<SyncplayRemoteState>? _stateSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<SyncplayChatMessage>? _chatSub;
  StreamSubscription<List<String>>? _rosterSub;

  /// 服务层保活定时器与最近一次上报时间。
  ///
  /// **必须有**：实测官方服务器会把约 13 秒不上报 `State` 的客户端移出房间
  /// （连接还在，但房间里已经没有我们了），表现就是「进房后很快自动退出」。
  /// 播放器在播时每 1.5 秒自己上报，这里让路；没在播（房主只建房没播放、
  /// 观众进房等房主）时由它顶上。
  Timer? _heartbeat;
  DateTime? _lastPublishAt;

  bool hosting = false;
  bool joined = false;

  String roomCode = '';
  String endPointText = defaultSyncPlayEndpoint;

  /// 房主身份。
  ///
  /// Syncplay 协议本身没有「房主」概念，这里用一条内部聊天控制消息
  /// (`@misa:host`) 声明；房主本人始终以本地 `hosting` 为准。
  String hostName = '';

  /// 房间成员（含自己）。来自 `List` 应答 + 成员的 joined / left 事件。
  final Set<String> _members = <String>{};
  List<String> get members => _members.toList()..sort();
  int get memberCount => _members.length;
  bool get isHost => hosting;

  /// 房间内聊天 / 系统消息（最多保留 200 条）。
  final List<PartyChatMessage> chats = <PartyChatMessage>[];

  /// 被房主移出时的提示；退出房间后仍保留，供界面显示一次。
  String kickedReason = '';

  /// 最近一次从房间里收到的、来自别人的状态。
  SyncplayRemoteState? remote;
  DateTime? _remoteAt;

  /// 远端状态的递增序号：每收到一条新的房间状态加一。
  ///
  /// 播放器据此保证同一条状态只被消费一次 —— 聊天、成员变动等无关通知
  /// 也会触发监听，不设序号会把旧的 doSeek 动作重复应用，把刚恢复
  /// 播放的房主又按回暂停。
  int remoteStateSeq = 0;

  String lastError = '';

  /// 房间当前在放的片名（由任何成员上报）。
  String currentFileName = '';

  /// 房主分发过来的本集可播地址；null 表示还没有、或观众端解码失败。
  ///
  /// 这是「没有订阅也能跟着看」的唯一来源。注意它**可能播不了**
  /// （网盘直链绑房主账号），播放失败时的处置在播放器侧。
  PartyMedia? sharedMedia;

  /// 收到新媒体的序号：播放器据此判断要不要重新起播，
  /// 避免每次 notifyListeners 都重复打开播放器。
  int sharedMediaSeq = 0;

  /// 房主解散房间（房主退出）时置位，供成员侧界面提示并退出。
  String roomClosedReason = '';

  /// 手动同步进度：最近一次全房间强制对齐的进度（秒）与序号。
  ///
  /// 房间内任何人点「同步进度」都会广播，播放器据 [syncSeq] 变化去 seek。
  double syncPosition = 0;
  int syncSeq = 0;

  /// 全房间最近一次同步的时间（发送或收到都刷新），用于 10 秒限频。
  DateTime? _lastSyncAt;
  static const Duration syncCooldown = Duration(seconds: 10);

  /// 最近一次广播播放地址时是否成功装进协议字段。
  /// false 表示地址过长，需要用户在界面上手动发给朋友。
  bool mediaSharedAutomatically = true;

  /// 房主自己分发的地址（回显用，避免房主也走「接收」路径）。
  PartyMedia? _outgoingMedia;

  String _lastSetName = '';
  String _lastMediaPayload = '';
  double _lastPosition = 0;
  bool _lastPaused = true;
  String _lastLocalChat = '';
  DateTime? _lastLocalChatAt;

  /// 房主分片发来的播放地址重组器。
  final PartyMediaAssembler _mediaAssembler = PartyMediaAssembler();

  /// 房间当前共享的播放地址（房主看自己发的，观众看收到的）。
  PartyMedia? get activeMedia => hosting ? _outgoingMedia : sharedMedia;

  /// 远程状态外推到「现在」：心跳上报时观众端用它，避免把本地暂停 / 拖动
  /// 当成新的房间状态去影响别人。
  double get remotePositionNow {
    final state = remote;
    if (state == null) return 0;
    if (state.paused) return state.position;
    final at = _remoteAt;
    if (at == null) return state.position;
    return state.position +
        DateTime.now().difference(at).inMilliseconds / 1000.0;
  }

  String? _myName;

  bool get active => hosting || joined;
  String get myName => _myName ?? deviceName();

  String get roomSummary => '$endPointText · 房间 $roomCode';

  String _inviteCode = '';
  String _inviteCodeKey = '';

  /// 房间邀请码（服务器 + 房间名的加密串）。
  ///
  /// 必须缓存：邀请码带随机 IV，每生成一次都不同，而房间面板会随着
  /// 心跳状态频繁重建 —— 不缓存的话用户看到的码一直变，复制到的和
  /// 界面显示的也对不上。
  String get inviteCode {
    final key = '$endPointText|$roomCode';
    if (key == _inviteCodeKey) return _inviteCode;
    _inviteCodeKey = key;
    _inviteCode = createPartyInvite(endPoint: endPointText, room: roomCode);
    return _inviteCode;
  }

  Future<void> startHost({
    String? endPoint,
    String? room,
    String? nickname,
  }) async {
    if (active) await leave();
    final target = _resolveEndPoint(endPoint);
    final name = _pickName(nickname);
    final roomName = (room ?? '').trim().isNotEmpty
        ? room!.trim()
        : generateRoomName();
    await _connect(target: target, room: roomName, nickname: name);
    hosting = true;
    joined = false;
    hostName = myName;
    _members
      ..clear()
      ..add(myName);
    unawaited(_sendControl('host'));
    notifyListeners();
  }

  Future<void> join({
    String? endPoint,
    required String room,
    String? nickname,
  }) async {
    if (active) await leave();
    final roomName = room.trim();
    if (roomName.isEmpty) {
      throw const FormatException('请填写房间名');
    }
    final target = _resolveEndPoint(endPoint);
    final name = _pickName(nickname);
    await _connect(target: target, room: roomName, nickname: name);
    hosting = false;
    joined = true;
    hostName = '';
    _members
      ..clear()
      ..add(myName);
    notifyListeners();
  }

  String _pickName(String? nickname) {
    final trimmed = (nickname ?? '').trim();
    return trimmed.isEmpty ? deviceName() : trimmed;
  }

  SyncPlayEndpoint _resolveEndPoint(String? raw) {
    final text = (raw ?? '').trim().isEmpty
        ? defaultSyncPlayEndpoint
        : raw!.trim();
    final parsed = parseSyncPlayEndpoint(text);
    if (parsed == null) {
      throw const FormatException('服务器地址格式应为 host:port');
    }
    return parsed;
  }

  Future<void> _connect({
    required SyncPlayEndpoint target,
    required String room,
    required String nickname,
  }) async {
    final client = (transportFactory ?? _defaultTransport)(
      target.host,
      target.port,
    );
    _client = client;
    _myName = nickname;
    roomCode = room;
    endPointText = target.label;
    lastError = '';
    remote = null;
    _remoteAt = null;
    hostName = '';
    kickedReason = '';
    currentFileName = '';
    chats.clear();
    _members.clear();
    // 先订阅再 join：服务器会在 Hello 后紧接着下发 Set/State/List，
    // 订阅晚了会把这些首包丢掉（观众表现为「进房了但拿不到房主地址」）。
    _roomSub = client.roomEvents.listen(_onRoomEvent);
    _stateSub = client.stateEvents.listen(_onState);
    _errorSub = client.errors.listen((message) {
      lastError = message;
      AppLog.w('party', 'Syncplay 错误：$message');
      notifyListeners();
    });
    _chatSub = client.chatEvents.listen(_onChat);
    _rosterSub = client.rosterEvents.listen(_onRoster);
    try {
      await client.connect(enableTls: target.isOfficial);
      await client.joinRoom(room: room, username: nickname);
    } catch (e) {
      await _cancelSubs();
      _stopHeartbeat();
      _client = null;
      await client.disconnect();
      throw Exception('连接 Syncplay 服务器失败：$e');
    }
    // 服务器会把用户名截断到 16 个字符、重名时还会改名：必须以它给的为准，
    // 否则「自己被移出房间」「自己的状态回显」都认不出来。
    final assigned = client.assignedUsername?.trim() ?? '';
    if (assigned.isNotEmpty) _myName = assigned;
    _members.add(myName);
    unawaited(client.requestList());
    _startHeartbeat();
    AppLog.i('party', '已加入 Syncplay 房间 $room @ ${target.label}（$nickname）');
  }

  void _startHeartbeat() {
    _heartbeat?.cancel();
    _lastPublishAt = null;
    _heartbeat = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_sendKeepAlive()),
    );
  }

  void _stopHeartbeat() {
    _heartbeat?.cancel();
    _heartbeat = null;
    _lastPublishAt = null;
  }

  /// 保活上报：复述「当前该有的状态」，不带 doSeek。
  ///
  /// 房主没有播放器时是「暂停在 0」；房主在播但控制器暂时没回调时按上次
  /// 上报时间外推，避免把观众反复拽回旧位置。观众还没收到房主状态时发中性
  /// 状态。房主端只跟随带 doSeek 的观众状态，其他观众只跟随房主，所以这些
  /// 保活包不会把任何人拽走，纯粹是让服务器知道我们还在房间里。
  Future<void> _sendKeepAlive() async {
    final client = _client;
    if (client == null || !active) return;
    final last = _lastPublishAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 3)) {
      return;
    }
    try {
      if (hosting) {
        var position = _lastPosition;
        if (!_lastPaused && last != null) {
          position += DateTime.now().difference(last).inMilliseconds / 1000.0;
        }
        await client.publish(position: position, paused: _lastPaused);
      } else {
        final state = remote;
        await client.publish(
          position: state == null ? 0 : remotePositionNow,
          paused: state?.paused ?? true,
        );
      }
      _lastPublishAt = DateTime.now();
    } catch (e) {
      AppLog.w('party', '房间保活上报失败：$e');
    }
  }

  void _onRoomEvent(SyncplayRoomEvent event) {
    switch (event.kind) {
      case SyncplayRoomEventKind.fileChanged:
        // 文件名可能是「剧名 · 集名」，也可能承载着编码后的播放地址（旧版本房主）。
        final media = PartyMedia.decode(event.fileName);
        if (media != null) {
          final changed = sharedMedia?.url != media.url;
          sharedMedia = media;
          currentFileName = media.episodeName.isEmpty
              ? media.title
              : '${media.title} · ${media.episodeName}';
          if (changed) {
            sharedMediaSeq++;
            AppLog.i(
              'party',
              '收到房间共享播放地址（${media.title} ${media.episodeName}）',
            );
          }
        } else {
          // 房主换集 / 换到无法分享地址的线路时会退回纯片名：观众端必须清掉
          // 上一集的地址，否则会一直拿着旧链接重播。同名重发（新人进房时房主
          // 会重发一遍）不算换集，不能把刚收到的地址抹掉。
          final changed = currentFileName != event.fileName;
          currentFileName = event.fileName;
          if (!hosting && changed) {
            sharedMedia = null;
            _mediaAssembler.reset();
          }
        }
        break;
      case SyncplayRoomEventKind.joined:
        if (event.room.isNotEmpty) roomCode = event.room;
        break;
      case SyncplayRoomEventKind.userJoined:
        if (event.username.isNotEmpty) {
          _members.add(event.username);
          _addChat('${event.username} 加入了房间', system: true);
          if (hosting) {
            // 新成员随时可能进来：把房主身份和当前这一集的地址再发一遍，
            // 否则后加入的人拿不到播放地址，只能干等。
            unawaited(_sendControl('host'));
            unawaited(_resendCurrentRoomState());
          }
        }
        break;
      case SyncplayRoomEventKind.userLeft:
        if (event.username.isNotEmpty) {
          _members.remove(event.username);
          if (event.username == myName) {
            // 服务器把我们自己移出了房间（连接还开着，房间里已经没有我们了）。
            // 保活正常时不会发生；真发生了必须明确退出，别留一个「看起来还在、
            // 其实已经死了」的房间。
            kickedReason = '服务器已把我们移出房间';
            _addChat(kickedReason, system: true);
            unawaited(leave(keepNotice: true));
            return;
          }
          _addChat('${event.username} 离开了房间', system: true);
          if (!hosting && event.username == hostName) {
            // 房主走了：房间解散，成员一起退出（否则成员会停在一个没人推资源的房间里）。
            hostName = '';
            roomClosedReason = '房主已离开房间';
            _addChat(roomClosedReason, system: true);
            unawaited(leave(keepNotice: true));
            return;
          }
        }
        break;
    }
    notifyListeners();
  }

  Future<void> _resendCurrentRoomState() async {
    final client = _client;
    if (client == null) return;
    if (_lastSetName.isEmpty) return;
    try {
      await client.setFile(name: _lastSetName, force: true);
      await client.publish(position: _lastPosition, paused: _lastPaused);
    } catch (e) {
      AppLog.w('party', '重新分发房间状态失败：$e');
    }
    // 后加入的人拿不到播放地址：把当前这一集的地址再发一遍。
    final media = _outgoingMedia;
    if (media != null) await _sendMediaCommands(media);
  }

  /// 把播放地址按分片控制消息发给房间。
  Future<void> _sendMediaCommands(PartyMedia media) async {
    for (final command in buildPartyMediaCommands(media)) {
      await _sendControl(command);
    }
  }

  void _onChat(SyncplayChatMessage message) {
    final text = message.message.trim();
    if (text.isEmpty) return;
    if (text.startsWith('@misa:')) {
      _handleControl(message.username, text.substring('@misa:'.length));
      return;
    }
    // 服务端通常会把我们刚发的消息回显回来；本地已经立即显示过，
    // 2 秒内同发送者同内容视为回显，避免重复。
    final lastAt = _lastLocalChatAt;
    if (message.username == myName &&
        text == _lastLocalChat &&
        lastAt != null &&
        DateTime.now().difference(lastAt) < const Duration(seconds: 2)) {
      return;
    }
    _addChat(
      text,
      sender: message.username.isEmpty ? '房间' : message.username,
      system: message.username.isEmpty,
    );
    notifyListeners();
  }

  void _handleControl(String sender, String command) {
    if (command == 'host') {
      if (!hosting && sender.isNotEmpty) {
        final changed = hostName != sender;
        hostName = sender;
        _members.add(sender);
        if (changed) {
          _addChat('$sender 是房主', system: true);
          notifyListeners();
        }
      }
      return;
    }
    // 播放地址分片：@misa:m:<序号>/<总数>:<分片>。
    if (command.startsWith(kPartyMediaChunkCommand)) {
      final chunk = parsePartyMediaCommand(command);
      if (chunk == null) return;
      // 自己的分片会被服务器回显；房主已知时只认房主发的，避免路人塞地址。
      if (sender == myName) return;
      if (hostName.isNotEmpty && sender != hostName) return;
      if (!_mediaAssembler.add(chunk)) return;
      final media = _mediaAssembler.take();
      if (media == null) return;
      final changed = sharedMedia?.url != media.url;
      sharedMedia = media;
      currentFileName = media.episodeName.isEmpty
          ? media.title
          : '${media.title} · ${media.episodeName}';
      if (changed) {
        sharedMediaSeq++;
        AppLog.i('party', '收到房间共享播放地址（${media.title} ${media.episodeName}）');
      }
      notifyListeners();
      return;
    }
    // 房主解散房间：成员跟着退出（房主 leave 前会广播 close）。
    if (command == 'close') {
      if (hosting || sender.isEmpty || sender != hostName) return;
      roomClosedReason = '房主已解散房间';
      _addChat(roomClosedReason, system: true);
      unawaited(leave(keepNotice: true));
      return;
    }
    // 手动同步进度：@misa:sync:<秒>。任何人都能发；10 秒限频，发/收都刷新锁。
    const syncPrefix = 'sync:';
    if (command.startsWith(syncPrefix)) {
      if (sender == myName) return; // 自己的回显
      final pos = double.tryParse(command.substring(syncPrefix.length).trim());
      if (pos == null || !pos.isFinite) return;
      if (!canSync) return; // 限频：10 秒内全房间只允许一次
      _lastSyncAt = DateTime.now();
      syncPosition = pos < 0 ? 0 : pos;
      syncSeq++;
      AppLog.i(
        'party',
        '收到手动同步：${syncPosition.toStringAsFixed(1)}s（来自 $sender）',
      );
      notifyListeners();
      return;
    }
    const kickPrefix = 'kick:';
    if (command.startsWith(kickPrefix)) {
      final target = command.substring(kickPrefix.length).trim();
      if (target.isEmpty) return;
      // 只认房主发来的移出指令：房间是公开的，任何人都能发聊天消息，
      // 不校验发送者的话，一句「@misa:kick:你的昵称」就能把你踢出去。
      if (hosting || sender.isEmpty || sender != hostName) return;
      if (target == myName) {
        kickedReason = '你已被房主移出房间';
        _addChat('你已被房主移出房间', system: true);
        unawaited(leave(keepNotice: true));
      }
      return;
    }
  }

  void _onRoster(List<String> names) {
    _members
      ..clear()
      ..addAll(names.where((name) => name.trim().isNotEmpty));
    _members.add(myName);
    if (!hosting && hostName.isNotEmpty && !_members.contains(hostName)) {
      hostName = '';
      _addChat('房主已离开房间', system: true);
    }
    notifyListeners();
  }

  void _addChat(String text, {String sender = '', bool system = false}) {
    chats.add(
      PartyChatMessage(
        sender: system ? '' : sender,
        text: text,
        at: DateTime.now(),
        system: system,
      ),
    );
    if (chats.length > 200) chats.removeRange(0, chats.length - 200);
  }

  Future<void> _sendControl(String payload) async {
    try {
      await _client?.sendChat('@misa:$payload');
    } catch (e) {
      AppLog.w('party', '发送房间控制消息失败：$e');
    }
  }

  /// 发送聊天消息。
  Future<void> sendChat(String text) async {
    final value = text.trim();
    if (value.isEmpty || !active) return;
    final client = _client;
    if (client == null) return;
    _lastLocalChat = value;
    _lastLocalChatAt = DateTime.now();
    _addChat(value, sender: myName);
    notifyListeners();
    try {
      await client.sendChat(value);
    } catch (e) {
      lastError = '发送消息失败：$e';
      notifyListeners();
    }
  }

  /// 全房间现在能否再发起一次手动同步（10 秒限频，发送方与接收方共用同一把锁）。
  bool get canSync {
    final at = _lastSyncAt;
    if (at == null) return true;
    return DateTime.now().difference(at) >= syncCooldown;
  }

  /// 距离下次可同步还剩多少秒（0 = 现在就能同步）。
  int get syncCooldownLeft {
    final at = _lastSyncAt;
    if (at == null) return 0;
    final left = syncCooldown - DateTime.now().difference(at);
    return left.isNegative ? 0 : left.inSeconds + 1;
  }

  /// 手动同步进度：把「我的当前进度」强制广播给全房间对齐。
  ///
  /// 房间内任何人都能发起（不区分房主 / 观众），用于网速差异导致进度漂移时手动拉齐。
  /// 10 秒内全房间只允许一次（发送与接收都会刷新 [_lastSyncAt]），避免互相来回拽。
  /// 返回 false 表示被限频拒绝。
  Future<bool> requestSync(double positionSeconds) async {
    if (!active) return false;
    if (!canSync) return false;
    _lastSyncAt = DateTime.now();
    syncPosition = positionSeconds < 0 ? 0 : positionSeconds;
    syncSeq++;
    notifyListeners();
    await _sendControl('sync:${syncPosition.toStringAsFixed(3)}');
    return true;
  }

  /// 房主移出成员。
  ///
  /// Syncplay 服务端没有踢人指令，这里用内部聊天消息通知目标客户端主动退出；
  /// 这是「客户端自觉」级别的管理，房间本身没有密码 / 权限体系。
  Future<void> kick(String username) async {
    final name = username.trim();
    if (!hosting || name.isEmpty || name == myName) return;
    await _sendControl('kick:$name');
    _members.remove(name);
    _addChat('已将 $name 移出房间', system: true);
    notifyListeners();
  }

  void _onState(SyncplayRemoteState state) {
    // 自己的状态会被服务端广播回来，按 setBy 过滤掉，避免自己跟自己对齐。
    if (state.setBy.isNotEmpty && state.setBy == myName) return;
    // 观众只跟随房主：其他观众的心跳 / 操作都先汇总到房主，再由房主的
    // 广播统一分发，避免观众之间互相拉扯。房主本人要接收观众状态
    // （暂停 / 拖动）后才能判断要不要跟随，所以只对观众侧过滤。
    if (!hosting &&
        hostName.isNotEmpty &&
        state.setBy.isNotEmpty &&
        state.setBy != hostName) {
      return;
    }
    remote = state;
    _remoteAt = DateTime.now();
    remoteStateSeq++;
    notifyListeners();
  }

  /// 上报本地播放状态。[force] 表示这是用户显式操作，其他端应直接对齐。
  ///
  /// [media] 非空时，把播放地址一并分发到房间（见 [PartyMedia]）。只在地址
  /// 变化时发送，避免每 1.5 秒重复塞一遍。
  ///
  /// **地址走聊天分片而不是 `Set.file.name`**：官方服务器会把文件名截断到
  /// 250 个字符，稍长的直链就被截成半截，观众端解不出来。
  Future<void> publish({
    required String title,
    required String episodeName,
    required double positionSeconds,
    required bool paused,
    bool force = false,
    PartyMedia? media,
  }) async {
    final client = _client;
    if (client == null || !active) return;
    // 片名进房间：Syncplay 用文件名判断「大家看的是不是同一集」。
    // 这里只放人话片名，地址走聊天分片。
    final label = episodeName.isEmpty ? title : '$title · $episodeName';
    _lastSetName = label;
    _lastPosition = positionSeconds;
    _lastPaused = paused;
    if (currentFileName != label) {
      currentFileName = label;
      unawaited(client.setFile(name: label));
    }
    if (media != null) {
      _outgoingMedia = media;
      final payload = media.encodePayload();
      if (payload == null || payload.length > kPartyMediaPayloadLimit) {
        mediaSharedAutomatically = false;
        AppLog.w('party', '播放地址为空或过长，无法随房间自动分发');
      } else {
        mediaSharedAutomatically = true;
        if (payload != _lastMediaPayload) {
          _lastMediaPayload = payload;
          unawaited(_sendMediaCommands(media));
        }
      }
    }
    try {
      _lastPublishAt = DateTime.now();
      await client.publish(
        position: positionSeconds,
        paused: paused,
        force: force,
      );
    } catch (e) {
      AppLog.w('party', '上报播放状态失败：$e');
    }
  }

  /// 观众端心跳：只上报「房主状态外推后的位置」，不携带本地暂停 / 拖动。
  ///
  /// Syncplay 服务端 4 秒收不到 State 会踢人。心跳永远复述房主状态且不带
  /// doSeek，房主会忽略它，因此观众的日常播放 / 缓冲抖动不会拉动房主。
  /// 观众的显式暂停 / 拖动走 [publishActive]。
  Future<void> publishPassive() async {
    final client = _client;
    final state = remote;
    if (client == null || state == null || hosting) return;
    try {
      _lastPublishAt = DateTime.now();
      await client.publish(position: remotePositionNow, paused: state.paused);
    } catch (e) {
      AppLog.w('party', '观众心跳上报失败：$e');
    }
  }

  /// 观众显式操作（暂停 / 拖动）：上报本地状态并带 doSeek 标记。
  ///
  /// 房主端只应用带 doSeek 的观众状态，所以「暂停 / 拖动可以影响房主」。
  /// 观众的继续播放、退出播放不调用这里，房主不受影响。
  Future<void> publishActive({
    required double positionSeconds,
    required bool paused,
  }) async {
    final client = _client;
    if (client == null || !active || hosting) return;
    try {
      _lastPublishAt = DateTime.now();
      await client.publish(
        position: positionSeconds,
        paused: paused,
        force: true,
      );
    } catch (e) {
      AppLog.w('party', '观众操作上报失败：$e');
    }
  }

  Future<void> leave({bool keepNotice = false}) async {
    final client = _client;
    // 房主退出 = 解散房间：断开前先广播 close，让成员跟着退（否则成员会留在
    // 一个没人推资源的房间里干等）。断开后就发不出去了，必须放最前面。
    if (hosting && client != null) {
      try {
        await client.sendChat('@misa:close');
      } catch (_) {
        // 发送失败不影响本地退出；成员侧还有「房主 userLeft」的兜底判断。
      }
    }
    _client = null;
    _stopHeartbeat();
    await _cancelSubs();
    if (client != null) await client.disconnect();
    hosting = false;
    joined = false;
    roomCode = '';
    remote = null;
    _remoteAt = null;
    currentFileName = '';
    sharedMedia = null;
    _outgoingMedia = null;
    mediaSharedAutomatically = true;
    lastError = '';
    hostName = '';
    _members.clear();
    chats.clear();
    _lastSetName = '';
    _lastMediaPayload = '';
    _mediaAssembler.reset();
    _lastPosition = 0;
    _lastPaused = true;
    _lastLocalChat = '';
    syncPosition = 0;
    syncSeq = 0;
    _lastSyncAt = null;
    if (!keepNotice) {
      kickedReason = '';
      roomClosedReason = '';
    }
    AppLog.i('party', '已退出一起看');
    notifyListeners();
  }

  Future<void> _cancelSubs() async {
    await _roomSub?.cancel();
    await _stateSub?.cancel();
    await _errorSub?.cancel();
    await _chatSub?.cancel();
    await _rosterSub?.cancel();
    _roomSub = null;
    _stateSub = null;
    _errorSub = null;
    _chatSub = null;
    _rosterSub = null;
  }

  @override
  void dispose() {
    final client = _client;
    _client = null;
    _stopHeartbeat();
    unawaited(() async {
      await _cancelSubs();
      if (client != null) await client.disconnect();
    }());
    super.dispose();
  }
}

/// 默认传输层：真实 socket 连接。
SyncplayTransport _defaultTransport(String host, int port) =>
    SyncplayClient(host: host, port: port);

/// 房间聊天 / 系统消息。
class PartyChatMessage {
  const PartyChatMessage({
    required this.sender,
    required this.text,
    required this.at,
    this.system = false,
  });

  final String sender;
  final String text;
  final DateTime at;
  final bool system;
}

/// 生成一个不容易撞上的房间名。
///
/// Syncplay 的房间**没有密码**，知道名字就能进。用随机码而不是
/// movie / test 这类可猜的名字，避免陌生人误入。
String generateRoomName() {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  final random = Random.secure();
  final code = List.generate(
    6,
    (_) => alphabet.codeUnitAt(random.nextInt(alphabet.length)),
  );
  return 'MisaTV-${String.fromCharCodes(code)}';
}
