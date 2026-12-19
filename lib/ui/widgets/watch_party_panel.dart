import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../models/vod.dart';
import '../../services/party/party_invite.dart';
import '../../services/party/party_media.dart';
import '../../services/party/watch_party.dart';
import '../../state/app_state.dart';
import '../raw_play.dart';

/// 一起看的房间管理：建房 / 加入 / 查看 / 退出。
///
/// 走 Syncplay 公共服务器，所以跨网也能用，不需要穿透、不需要装额外软件。
///
/// 房间会**同时分发本集播放地址**（见 PartyMedia）：房主取到的直链随房间
/// 发给所有人，观众就算没有任何订阅也能直接播同一部片。地址可能是带时效的
/// 网盘直链，所以界面上要提醒「过期就让房主重发」。
class WatchPartyPanel extends StatefulWidget {
  const WatchPartyPanel({super.key, required this.app});

  final AppState app;

  @override
  State<WatchPartyPanel> createState() => _WatchPartyPanelState();
}

class _WatchPartyPanelState extends State<WatchPartyPanel> {
  int _appliedMediaSeq = 0;

  @override
  void initState() {
    super.initState();
    widget.app.watchParty.addListener(_maybeOpenShared);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOpenShared());
  }

  @override
  void dispose() {
    widget.app.watchParty.removeListener(_maybeOpenShared);
    super.dispose();
  }

  /// 观众不需要先打开播放器：房主一开始播放，这里直接拉起播放器。
  ///
  /// 只在当前没有播放器时自动开；已经在播放器里的观众由 PlayerPage 的
  /// `_onPartyUpdate` 负责应用共享地址，避免叠两层页面。
  void _maybeOpenShared() {
    if (!mounted) return;
    final party = widget.app.watchParty;
    final seq = party.sharedMediaSeq;
    if (party.hosting || seq == _appliedMediaSeq) return;
    final media = party.sharedMedia;
    if (media == null || media.url.trim().isEmpty) return;
    _appliedMediaSeq = seq;
    if (widget.app.isPlayingSomething) return;
    unawaited(openPartyMedia(context, widget.app, media));
  }

  @override
  Widget build(BuildContext context) {
    final party = widget.app.watchParty;
    return ListenableBuilder(
      listenable: party,
      builder: (context, _) {
        if (party.active) return _RoomView(app: widget.app, party: party);
        return _EntryView(app: widget.app, party: party);
      },
    );
  }
}

/// 观众打开房主分享的这一集（自动打开 / 面板里的手动按钮共用）。
Future<void> openPartyMedia(
  BuildContext context,
  AppState app,
  PartyMedia media,
) async {
  if (media.url.trim().isEmpty) return;
  final party = app.watchParty;
  await openRawPlayback(
    context,
    title: media.title.isEmpty ? '一起看' : media.title,
    subtitle: '一起看 · ${party.roomCode}',
    episodes: [
      Episode(
        name: media.episodeName.isEmpty ? '共享播放' : media.episodeName,
        url: media.url,
      ),
    ],
    flag: media.flag.isEmpty ? '一起看' : media.flag,
    headers: media.headers,
    sourceKey: 'party',
    startPositionMs:
        party.remote?.positionDuration.inMilliseconds ?? media.positionMs,
    forceEmbedded: true,
  );
}

/// 播放器内打开一起看面板（成员 / 聊天 / 房主管理）。
Future<void> showWatchPartySheet(BuildContext context, AppState app) async {
  final theme = Theme.of(context);
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: theme.colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(ctx).bottom,
        left: 20,
        right: 20,
        top: 12,
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: WatchPartyPanel(app: app),
          ),
        ),
      ),
    ),
  );
}

class _EntryView extends StatelessWidget {
  const _EntryView({required this.app, required this.party});

  final AppState app;
  final WatchPartyService party;

  Future<void> _host(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    // 官方服务器在欧洲，大陆用户延迟偏高，且 CDN 无法代理这种原始 TCP
    // 协议；能真正降低延迟的只有把服务端部署到离自己近的机器上，
    // 所以建房时必须允许房主自选服务器（观众端一直都能填）。
    final endpoint = TextEditingController(text: party.endPointText);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('创建一起看房间'),
        content: SizedBox(
          width: 460,
          child: TextField(
            controller: endpoint,
            decoration: const InputDecoration(
              labelText: 'Syncplay 服务器',
              helperText: '默认官方服务器；延迟高时可填自建服务器（host:port）',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    final server = endpoint.text.trim();
    endpoint.dispose();
    if (confirmed != true) return;
    try {
      await party.startHost(endPoint: server);
      messenger.showSnackBar(
        SnackBar(
          content: Text('房间已创建：${party.roomCode}（服务器 ${party.endPointText}）'),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('创建房间失败：$e')));
    }
  }

  Future<void> _join(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final invite = TextEditingController();
    final room = TextEditingController();
    final nickname = TextEditingController(text: party.myName);
    final endpoint = TextEditingController(text: party.endPointText);
    var inviteError = '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('加入一起看'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: invite,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: '邀请码（可选）',
                    hintText: '粘贴房主发来的 MISAPARTY1.…',
                    helperText: '邀请码会自动填好服务器和房间名',
                    errorText: inviteError.isEmpty ? null : inviteError,
                  ),
                  onChanged: (value) {
                    final parsed = parsePartyInvite(value);
                    if (parsed == null) {
                      if (inviteError.isNotEmpty) {
                        setDialogState(() => inviteError = '');
                      }
                      return;
                    }
                    room.text = parsed.room;
                    endpoint.text = parsed.endPoint;
                    setDialogState(() => inviteError = '');
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: room,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(
                    labelText: '房间名',
                    hintText: '向房主要 MisaTV-XXXXXX',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nickname,
                  decoration: const InputDecoration(
                    labelText: '你的昵称',
                    helperText: '会显示在房间里，方便房主认出你',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: endpoint,
                  decoration: const InputDecoration(
                    labelText: 'Syncplay 服务器',
                    helperText: '必须与房主一致；用邀请码加入时自动填写',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                final raw = invite.text.trim();
                if (raw.isNotEmpty && parsePartyInvite(raw) == null) {
                  setDialogState(() => inviteError = '邀请码无效或已损坏');
                  return;
                }
                Navigator.of(ctx).pop(true);
              },
              child: const Text('加入'),
            ),
          ],
        ),
      ),
    );
    final parsedInvite = parsePartyInvite(invite.text);
    final roomName = parsedInvite?.room ?? room.text.trim();
    final name = nickname.text.trim();
    final server = parsedInvite?.endPoint ?? endpoint.text.trim();
    invite.dispose();
    room.dispose();
    nickname.dispose();
    endpoint.dispose();
    if (confirmed != true) return;
    try {
      await party.join(endPoint: server, room: roomName, nickname: name);
      messenger.showSnackBar(
        const SnackBar(content: Text('已加入房间；房主开始播放后会自动打开播放器')),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('加入失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '通过 Syncplay 服务器跨网同步播放进度，同一房间的人一起播放 / 暂停 / 拖动。'
          '不需要内网穿透，也不需要安装其他软件；默认官方服务器在欧洲，'
          '对操作延迟敏感时可改用自建的近地服务器。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
            height: 1.5,
          ),
        ),
        const SizedBox(height: 10),
        _notice(theme),
        if (party.kickedReason.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              party.kickedReason,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
        ],
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.add_rounded),
          title: const Text('创建房间'),
          subtitle: const Text('生成房间名，发给朋友一起加入'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _host(context),
        ),
        const Divider(height: 12),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.login_rounded),
          title: const Text('加入房间'),
          subtitle: const Text('输入房主给你的房间名'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => _join(context),
        ),
      ],
    );
  }

  /// 必须显式告知：房间不共享资源。
  Widget _notice(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.tertiaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: theme.colorScheme.tertiary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '房主播放后，这集的播放地址会随房间发给大家，没有订阅也能直接看。'
              '网盘地址通常几十分钟后失效，打不开时让房主重新播放一次即可。'
              '地址过长时会自动分享失败，需要房主手动发送。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RoomView extends StatelessWidget {
  const _RoomView({required this.app, required this.party});

  final AppState app;
  final WatchPartyService party;

  Widget _row(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value.isEmpty ? '—' : value,
              style: theme.textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final remote = party.remote;
    final inviteCode = party.inviteCode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _row(theme, '身份', party.hosting ? '房主（控制端）' : '观众（跟随端）'),
        _row(
          theme,
          '房主',
          party.hostName.isEmpty
              ? (party.hosting ? party.myName : '—')
              : party.hostName,
        ),
        _row(theme, '成员', '${party.memberCount} 人'),
        _row(theme, '服务器', party.endPointText),
        _row(theme, '房间名', party.roomCode),
        if (inviteCode.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 84,
                  child: Text(
                    '邀请码',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ),
                Expanded(
                  child: SelectableText(
                    inviteCode,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '复制邀请码',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: inviteCode));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('邀请码已复制；只有 MisaTV 能读取，发给朋友即可加入'),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 84, bottom: 6),
            child: Text(
              '对方在「加入房间」里粘贴邀请码，会自动填好服务器和房间名。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
              ),
            ),
          ),
        ],
        if (party.currentFileName.isNotEmpty)
          _row(theme, '正在看', party.currentFileName),
        if (remote != null && !party.hosting)
          _row(
            theme,
            '房主进度',
            '${_fmt(remote.position)} · ${remote.paused ? '暂停' : '播放'}'
                '${remote.setBy.isEmpty ? '' : '（${remote.setBy}）'}',
          ),
        if (remote != null && remote.rtt > 0 && !party.hosting)
          _row(theme, '网络延迟', '${(remote.rtt * 1000).round()} ms'),
        if (party.lastError.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              party.lastError,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        const SizedBox(height: 10),
        Text(
          party.hosting
              ? '你是房主：你的播放 / 暂停 / 拖动会同步给观众，成员列表里可以移除观众。'
              : '观众模式：进度跟随房主；你的暂停 / 拖动会影响房主，'
                    '开始播放 / 退出播放不会。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
            height: 1.5,
          ),
        ),
        const SizedBox(height: 12),
        if (!party.hosting && party.activeMedia != null) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () => openPartyMedia(context, app, party.activeMedia!),
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('播放房主分享的这一集'),
            ),
          ),
          const SizedBox(height: 12),
        ],
        _MembersList(party: party),
        const SizedBox(height: 12),
        _ChatSection(party: party),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () {
              party.leave();
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('已退出一起看')));
            },
            icon: const Icon(Icons.logout_rounded),
            label: const Text('退出房间'),
          ),
        ),
      ],
    );
  }

  String _fmt(double seconds) {
    final total = seconds.round();
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }
}

class _MembersList extends StatelessWidget {
  const _MembersList({required this.party});

  final WatchPartyService party;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final host = party.hosting ? party.myName : party.hostName;
    final members = party.members;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '房间成员（${party.memberCount}）',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 4),
        if (members.isEmpty)
          Text('正在获取成员…', style: theme.textTheme.bodySmall)
        else
          for (final name in members)
            Row(
              children: [
                Icon(
                  name == host
                      ? Icons.workspace_premium_rounded
                      : Icons.person_rounded,
                  size: 17,
                  color: name == host
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name == party.myName ? '$name（我）' : name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                if (party.isHost && name != party.myName)
                  IconButton(
                    tooltip: '移出房间',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => party.kick(name),
                    icon: const Icon(Icons.person_remove_rounded, size: 18),
                  )
                else if (name == host)
                  Text(
                    '房主',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
              ],
            ),
      ],
    );
  }
}

class _ChatSection extends StatelessWidget {
  const _ChatSection({required this.party});

  final WatchPartyService party;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '聊天',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          height: 150,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.35,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: party.chats.isEmpty
              ? Center(
                  child: Text(
                    '还没有消息，打个招呼吧',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                    ),
                  ),
                )
              : ListView.builder(
                  reverse: true,
                  shrinkWrap: true,
                  itemCount: party.chats.length,
                  itemBuilder: (context, index) {
                    // reverse: 最新消息固定在底部，不会因为内容变长被顶出视野。
                    final chat = party.chats[party.chats.length - 1 - index];
                    if (chat.system) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          chat.text,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.5,
                            ),
                          ),
                        ),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '${chat.sender}: ',
                              style: TextStyle(
                                color: chat.sender == party.hostName
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.onSurface,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            TextSpan(text: chat.text),
                          ],
                        ),
                        style: theme.textTheme.bodySmall,
                      ),
                    );
                  },
                ),
        ),
        const SizedBox(height: 6),
        _ChatComposer(onSend: party.sendChat),
      ],
    );
  }
}

class _ChatComposer extends StatefulWidget {
  const _ChatComposer({required this.onSend});

  final Future<void> Function(String text) onSend;

  @override
  State<_ChatComposer> createState() => _ChatComposerState();
}

class _ChatComposerState extends State<_ChatComposer> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    _controller.clear();
    await widget.onSend(text);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _controller,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => _send(),
            decoration: const InputDecoration(
              isDense: true,
              hintText: '发条消息…',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton.filled(
          onPressed: _send,
          icon: const Icon(Icons.send_rounded, size: 18),
        ),
      ],
    );
  }
}
