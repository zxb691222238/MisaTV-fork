part of '../player_page.dart';

/// 设备流转：把当前正在播的这一集交给局域网里另一台 MisaTV。
///
/// 由 [player_page.dart] 的 part 拆出，仍可访问 State 私有成员。
extension _PlayerFlowExt on _PlayerPageState {
  /// 打开「流转到其他设备」面板。
  Future<void> _flowToDevice() async {
    final current = _currentPlay;
    if (current == null || current.url.trim().isEmpty) {
      _toast('还没有可流转的播放地址');
      return;
    }
    final app = _app;
    // 没在「主动寻找」时先启动：设备发现需要一个 UDP 监听 + HTTP 服务。
    //
    // ★ 判据必须是 active 而不是 flowReady（socket 已绑定）：本机只要开过
    // 「接收设备流转」，listenOnly() 早就占住了 9981，flowReady 恒为真，
    // 跳过 startFlow() 就永远不会广播 probe —— 面板一直「搜索中…」，
    // 只能手动填 IP（实测所有端都搜不到设备就是这个原因）。
    if (!app.lanDiscovery.active) {
      try {
        await app.startFlow();
      } catch (e) {
        _toast('设备流转启动失败：$e');
        return;
      }
    }
    if (!mounted) return;
    final device = await showFlowDeviceSheet(
      context,
      devices: app.lanDiscovery,
      selfName: app.syncDeviceName,
    );
    if (device == null) {
      // 取消了：流转是一次性的，收起发现，不留后台广播。
      try {
        await app.stopFlow();
      } catch (_) {}
      return;
    }
    if (!mounted) {
      try {
        await app.stopFlow();
      } catch (_) {}
      return;
    }

    final source = app.preparePlay(current, forceRelay: true);
    final payload = FlowPayload(
      vodName: _detail.name,
      episodeName: _episodeName,
      episodeIndex: _index,
      url: source.url,
      fromDevice: app.syncDeviceName,
      flag: _flag,
      positionMs: _position.inMilliseconds,
      headers: source.headers,
      pic: _detail.pic,
      sourceName: _site.displayName,
      sourceKey: _detail.sourceKey,
      vodId: _detail.id,
      sentAtMs: DateTime.now().millisecondsSinceEpoch,
      // 接收方退出播放后用它把进度回传回来（地址用请求来源 IP）。
      replyPort: app.lanServer.port,
    );
    _toast('正在推送到 ${device.name}…');
    final error = await FlowClient.push(device: device, payload: payload);
    // 无论成败都收起：一次流转用一次，不常驻广播。收起失败不能挡住退出播放。
    try {
      await app.stopFlow();
    } catch (_) {}
    if (!mounted) return;
    if (error != null) {
      _toast('流转失败：$error');
      return;
    }
    // 推送成功后结束本机播放：用户意图是「换到那台设备上继续看」，
    // 两台同时播会互相干扰（尤其是同一网盘账号的并发限制）。
    AppLog.i('lan', '流转已送达 ${device.name}，退出本机播放器');
    try {
      await _controller?.pause();
    } catch (_) {
      // 内核已释放时忽略。
    }
    _toast('已在 ${device.name} 上开始播放');
    await _exitPage();
  }
}

/// 设备选择面板：列出局域网里在线的 MisaTV，点击即流转。
Future<LanDevice?> showFlowDeviceSheet(
  BuildContext context, {
  required LanDiscovery devices,
  required String selfName,
}) {
  return showModalBottomSheet<LanDevice>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _FlowDeviceSheet(devices: devices, selfName: selfName),
  );
}

class _FlowDeviceSheet extends StatefulWidget {
  const _FlowDeviceSheet({required this.devices, required this.selfName});

  final LanDiscovery devices;
  final String selfName;

  @override
  State<_FlowDeviceSheet> createState() => _FlowDeviceSheetState();
}

class _FlowDeviceSheetState extends State<_FlowDeviceSheet> {
  late List<LanDevice> _list = widget.devices.devices;
  StreamSubscription<List<LanDevice>>? _sub;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // 边等边刷：设备可能在面板打开之后才公告上来。
    _sub = widget.devices.changes.listen((list) {
      if (mounted) setState(() => _list = list);
    });
    // 过期剔除是靠时间判断的，没有事件也要定期刷新一次，否则离线的设备会一直挂着。
    _tick = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted) return;
      final next = widget.devices.devices;
      if (next.length != _list.length) setState(() => _list = next);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tick?.cancel();
    super.dispose();
  }

  IconData _iconOf(String platform) => switch (platform) {
    'android' => Icons.phone_android_rounded,
    'macos' => Icons.laptop_mac_rounded,
    'linux' => Icons.computer_rounded,
    'web' => Icons.language_rounded,
    _ => Icons.desktop_windows_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('流转到其他设备', style: theme.textTheme.titleLarge),
                const Spacer(),
                Text(
                  _list.isEmpty ? '搜索中…' : '${_list.length} 台设备',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '把当前这一集推到同一局域网的 MisaTV 上继续播。'
              '推送成功后本机会退出播放。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                height: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            if (_list.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Column(
                  children: [
                    const SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                    const SizedBox(height: 14),
                    Text('正在查找局域网里的 MisaTV…', style: theme.textTheme.bodySmall),
                    const SizedBox(height: 6),
                    Text(
                      '目标设备只要在「功能 → 接收设备流转」里开启接收即可，'
                      '不需要打开播放器。\n'
                      '若一直找不到：确认两台设备在同一网段；安卓需保持应用在前台；'
                      'Windows 首次收到回包时防火墙会弹窗，需要放行 '
                      'UDP $LanDiscovery.discoveryPort。',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.45,
                        ),
                        height: 1.6,
                      ),
                    ),
                  ],
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: _list.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (_, i) {
                    final device = _list[i];
                    final online =
                        DateTime.now().difference(device.lastSeenAt).inSeconds <
                        6;
                    return ListTile(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      tileColor: theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.4),
                      leading: Icon(_iconOf(device.platform)),
                      title: Text(device.name),
                      subtitle: Text(
                        '${device.baseUrl} · '
                        '${online ? '在线' : '刚离线'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.north_east_rounded, size: 18),
                      onTap: () => Navigator.of(context).pop(device),
                    );
                  },
                ),
              ),
            const SizedBox(height: 10),
            Row(
              children: [
                TextButton.icon(
                  onPressed: _manualAdd,
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: const Text('手动添加'),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// UDP 广播被防火墙/网段隔离挡住时，允许直接填 `IP:端口`。
  ///
  /// 端口默认 9979（[LanServer.defaultPort]），只接受 IPv4 / 主机名。
  Future<void> _manualAdd() async {
    var draft = '';
    final input = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('手动添加设备'),
        content: TextFormField(
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '对方地址',
            hintText: '例如 192.168.1.20 或 192.168.1.20:9979',
            helperText: '对方需在「功能 → 接收设备流转」中开启接收',
          ),
          onChanged: (text) => draft = text,
          onFieldSubmitted: (text) => Navigator.of(ctx).pop(text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(draft),
            child: const Text('连接'),
          ),
        ],
      ),
    );
    if (!mounted || input == null) return;
    var text = input.trim();
    if (text.isEmpty) return;
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('地址格式不对，示例：192.168.1.20:9979')),
      );
      return;
    }
    final port = uri.hasPort ? uri.port : 9979;
    Navigator.of(context).pop(
      LanDevice(
        id: 'manual:${uri.host}:$port',
        name: '${uri.host}:$port',
        host: uri.host,
        port: port,
        platform: 'unknown',
        lastSeenAt: DateTime.now(),
      ),
    );
  }
}
