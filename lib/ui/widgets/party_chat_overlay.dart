import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';

import '../../services/party/watch_party.dart';
import '../../state/app_state.dart';

/// 一起看：聊天消息像弹幕一样在画面上滚过去。
///
/// 与弹幕的区分：固定在画面上方的三条泳道、带半透明胶囊底、发送者名字单独
/// 着色（房主用强调色并显示「房主」），每条**只滚一次**，滚完即消失。
class PartyChatDanmaku extends StatefulWidget {
  const PartyChatDanmaku({super.key, required this.app});

  final AppState app;

  @override
  State<PartyChatDanmaku> createState() => _PartyChatDanmakuState();
}

class _PartyChatDanmakuState extends State<PartyChatDanmaku>
    with SingleTickerProviderStateMixin {
  static const _lanes = 3;
  static const _laneHeight = 34.0;
  static const _topInset = 64.0;

  /// 滚动速度（像素/秒）：从设置读取（默认 48，原 96 的一半，方便读完整句）。
  double get _speed => widget.app.danmakuSettings.partyChatSpeed;

  static const _fontSize = 15.0;

  final List<_ChatBubble> _bubbles = [];
  int _seen = 0;
  double _width = 0;
  late final Ticker _ticker;

  @override
  void initState() {
    super.initState();
    // 只滚「之后新来的」消息，不回放历史。
    _seen = widget.app.watchParty.chats.length;
    widget.app.watchParty.addListener(_onParty);
    _ticker = createTicker(_onTick)..start();
  }

  @override
  void dispose() {
    widget.app.watchParty.removeListener(_onParty);
    _ticker.dispose();
    super.dispose();
  }

  void _onTick(Duration _) {
    if (_bubbles.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    _bubbles.removeWhere((b) => now - b.startMs >= b.durationMs);
    if (mounted) setState(() {});
  }

  void _onParty() {
    final chats = widget.app.watchParty.chats;
    // 退出房间会清空列表：重新对齐，不能把旧消息再滚一遍。
    if (chats.length < _seen) {
      _seen = chats.length;
      return;
    }
    if (chats.length == _seen) return;
    final fresh = chats.sublist(_seen);
    _seen = chats.length;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final chat in fresh) {
      if (chat.system || chat.text.trim().isEmpty) continue;
      _spawn(chat, now);
    }
    if (mounted && _bubbles.isNotEmpty) setState(() {});
  }

  void _spawn(PartyChatMessage chat, int now) {
    final party = widget.app.watchParty;
    final host = party.hosting ? party.myName : party.hostName;
    final isHost = host.isNotEmpty && chat.sender == host;
    final label = isHost ? '房主' : (chat.sender.isEmpty ? '房间' : chat.sender);
    final width = _measure(label, chat.text);
    final durationMs = ((_width + width) / _speed * 1000).round().clamp(
      4000,
      60000,
    );
    // 选最空闲的一行：这一行最后一条开始得最早。
    var lane = 0;
    var oldest = 1 << 62;
    for (var i = 0; i < _lanes; i++) {
      var last = 0;
      for (final bubble in _bubbles) {
        if (bubble.lane == i && bubble.startMs > last) last = bubble.startMs;
      }
      if (last < oldest) {
        oldest = last;
        lane = i;
      }
    }
    _bubbles.add(
      _ChatBubble(
        lane: lane,
        label: label,
        text: chat.text,
        isHost: isHost,
        startMs: now,
        durationMs: durationMs,
        width: width,
      ),
    );
  }

  double _measure(String label, String text) {
    final theme = Theme.of(context);
    final labelPainter = TextPainter(
      text: TextSpan(
        text: '$label：',
        style: TextStyle(
          fontSize: _fontSize,
          fontWeight: FontWeight.w800,
          color: theme.colorScheme.primary,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final textPainter = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(
          fontSize: _fontSize,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    // 胶囊左右内边距 12 + 边框 1。
    return math.max(labelPainter.width, 0) + textPainter.width + 26;
  }

  @override
  Widget build(BuildContext context) {
    if (_bubbles.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        _width = constraints.maxWidth;
        final now = DateTime.now().millisecondsSinceEpoch;
        return IgnorePointer(
          child: Stack(
            children: [
              for (final bubble in _bubbles)
                Positioned(
                  top: _topInset + bubble.lane * _laneHeight,
                  left:
                      _width -
                      (_width + bubble.width) *
                          ((now - bubble.startMs) / bubble.durationMs),
                  child: _bubble(bubble),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _bubble(_ChatBubble bubble) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.58),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${bubble.label}：',
            style: TextStyle(
              fontSize: _fontSize,
              fontWeight: FontWeight.w800,
              color: bubble.isHost
                  ? theme.colorScheme.primary
                  : Colors.white.withValues(alpha: 0.78),
            ),
          ),
          Text(
            bubble.text,
            style: const TextStyle(
              fontSize: _fontSize,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatBubble {
  const _ChatBubble({
    required this.lane,
    required this.label,
    required this.text,
    required this.isHost,
    required this.startMs,
    required this.durationMs,
    required this.width,
  });

  final int lane;
  final String label;
  final String text;
  final bool isHost;
  final int startMs;
  final int durationMs;
  final double width;
}

/// 一起看：可拖到屏幕四角的小悬浮窗，点开就能发聊天消息。
///
/// 消息走 [WatchPartyService.sendChat]，与房间面板里的聊天框是同一条通道。
class PartyChatFab extends StatefulWidget {
  const PartyChatFab({
    super.key,
    required this.app,
    this.controlsVisible = true,
  });

  final AppState app;

  /// 控制栏隐藏时把悬浮窗压暗，避免挡住画面。
  final bool controlsVisible;

  @override
  State<PartyChatFab> createState() => _PartyChatFabState();
}

class _PartyChatFabState extends State<PartyChatFab> {
  static const _size = 46.0;
  static const _edge = 16.0;

  /// 顶部 / 底部留给标题栏与控制条，避免悬浮窗压住按钮。
  static const _topSafe = 64.0;
  static const _bottomSafe = 132.0;

  Offset? _position;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final fallback = Offset(
      screen.width - _size - _edge,
      screen.height - _size - _bottomSafe,
    );
    final raw = _position ?? fallback;
    final left = raw.dx
        .clamp(_edge, math.max(_edge, screen.width - _size - _edge))
        .toDouble();
    final top = raw.dy
        .clamp(
          _topSafe,
          math.max(_topSafe, screen.height - _size - _bottomSafe),
        )
        .toDouble();
    return Positioned(
      left: left,
      top: top,
      child: GestureDetector(
        onTap: _openInput,
        onPanUpdate: (details) => setState(() {
          _position = Offset(left + details.delta.dx, top + details.delta.dy);
        }),
        onPanEnd: (_) => _snap(screen, left, top),
        child: Opacity(
          opacity: widget.controlsVisible ? 0.92 : 0.36,
          child: Container(
            width: _size,
            height: _size,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.58),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
            ),
            child: const Icon(
              Icons.chat_bubble_outline_rounded,
              color: Colors.white,
              size: 22,
            ),
          ),
        ),
      ),
    );
  }

  /// 松手后吸附到最近的角。
  void _snap(Size screen, double left, double top) {
    final right = screen.width - _size - _edge;
    final bottom = screen.height - _size - _bottomSafe;
    final target = Offset(
      left < screen.width / 2 ? _edge : right,
      top < screen.height / 2 ? _topSafe : bottom,
    );
    setState(() => _position = target);
  }

  Future<void> _openInput() async {
    var draft = '';
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('发送聊天消息'),
        content: TextField(
          autofocus: true,
          decoration: const InputDecoration(hintText: '说点什么…'),
          onChanged: (value) => draft = value,
          onSubmitted: (value) => Navigator.of(ctx).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(draft),
            child: const Text('发送'),
          ),
        ],
      ),
    );
    final value = (text ?? '').trim();
    if (value.isEmpty || !mounted) return;
    await widget.app.watchParty.sendChat(value);
  }
}
