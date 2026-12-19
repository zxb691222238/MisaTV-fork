import 'package:material_ui/material_ui.dart';

import 'dart:async';

import 'package:flutter/services.dart';

import '../../../app.dart';
import '../../../core/app_variant.dart';
import '../../immersive/immersive_tokens.dart';
import '../../immersive/tv_keys.dart';

/// 面板是否按遥控器语义运行（TV 版或沉浸模式）。
///
/// 普通模式（安卓 / Windows 常规播放器）只有触摸和鼠标，没有遥控器：焦点环
/// 既不能帮用户找到光标位置，也谈不上好看，只会碍眼。所以只有遥控器语义下
/// 才画环，焦点行为本身不变（返回键逐层关闭、方向键遍历仍然可用）。
bool playerSheetTvSemantics(BuildContext context) {
  if (kMisaTv) return true;
  final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
  return scope?.notifier?.playerSettings.immersiveMode ?? false;
}

/// 当前打开的播放器面板层数。
///
/// 面板是 `showModalBottomSheet` 推出来的独立路由，焦点会被路由自己接管，
/// 播放器根上的 `Focus.onKeyEvent` 通常收不到面板里的按键；用全局计数只是
/// 兜底 —— 万一焦点还留在播放器上，返回键也必须先关面板而不是直接退出。
final ValueNotifier<int> playerSheetDepth = ValueNotifier<int>(0);

/// 统一的播放器底部面板：首项自动聚焦、方向键可遍历、返回键关闭本层。
///
/// 面板内控件的激活（OK / Enter）交给控件自己；这里只负责三件事：
/// 标题与外框、返回键逐层关闭、把焦点放到第一个可聚焦的条目上。
Future<T?> showPlayerSheet<T>(
  BuildContext context, {
  required String title,
  required WidgetBuilder builder,
  bool autofocusFirst = true,
  bool rightDrawer = false,
  FocusNode? restoreFocus,
}) {
  playerSheetDepth.value = playerSheetDepth.value + 1;
  var released = false;
  void release() {
    if (released) return;
    released = true;
    playerSheetDepth.value = playerSheetDepth.value - 1;
  }

  if (!rightDrawer) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(ImmersiveTokens.radiusSheet),
        ),
      ),
      builder: (ctx) => _PlayerSheetFrame(
        title: title,
        autofocusFirst: autofocusFirst,
        builder: builder,
      ),
    ).whenComplete(release);
  }

  // 宽桌面右侧抽屉：从右侧滑入，保留同一套焦点/Esc 关闭逻辑；
  // 关闭后把焦点还给打开前的入口控件（切换选集/线路后回原入口）。
  final previousFocus = restoreFocus ?? FocusManager.instance.primaryFocus;
  final width = (MediaQuery.sizeOf(context).width * 0.38).clamp(340.0, 480.0);
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: title,
    barrierColor: Colors.black54,
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (dialogCtx, _, _) => Align(
      alignment: Alignment.centerRight,
      child: Material(
        key: const ValueKey('player-side-drawer'),
        color: Theme.of(dialogCtx).colorScheme.surface,
        elevation: 16,
        child: SizedBox(
          width: width,
          height: double.infinity,
          child: SafeArea(
            left: false,
            child: _PlayerSheetFrame(
              title: title,
              autofocusFirst: autofocusFirst,
              builder: builder,
            ),
          ),
        ),
      ),
    ),
    transitionBuilder: (ctx, animation, _, child) => SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(1, 0),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ).whenComplete(() {
    release();
    if (previousFocus != null &&
        (previousFocus.context?.mounted ?? false) &&
        previousFocus.canRequestFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (previousFocus.context?.mounted ?? false) {
          previousFocus.requestFocus();
        }
      });
    }
  });
}

/// 聚合面板里的一项：图标 + 标题 + 当前值摘要，OK 进入对应面板。
class PlayerMenuEntry {
  const PlayerMenuEntry({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final bool enabled;
}

/// 聚合面板：把播放器的二级面板收进一张遥控器可遍历的列表。
Future<void> showPlayerMenuSheet(
  BuildContext context, {
  required List<PlayerMenuEntry> entries,
  String title = '菜单',
}) {
  return showPlayerSheet<void>(
    context,
    title: title,
    builder: (ctx) => SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final entry in entries)
            PlayerSheetTile(
              leading: Icon(entry.icon),
              title: entry.title,
              subtitle: entry.subtitle,
              enabled: entry.enabled,
              onTap: () {
                Navigator.of(ctx).pop();
                entry.onTap();
              },
            ),
        ],
      ),
    ),
  );
}

/// 面板里的一行可聚焦条目。
///
/// 自己包焦点而不是直接用 `ListTile`：ListTile 会再造一层可聚焦的 InkWell，
/// 遥控器方向键会在两层之间来回跳。聚焦时画令牌焦点环 + 发光。
class PlayerSheetTile extends StatefulWidget {
  const PlayerSheetTile({
    super.key,
    required this.leading,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.trailing,
    this.enabled = true,
    this.focusNode,
    this.autofocus = false,
  });

  final Widget leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback onTap;
  final bool enabled;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  State<PlayerSheetTile> createState() => _PlayerSheetTileState();
}

class _PlayerSheetTileState extends State<PlayerSheetTile> {
  bool _focused = false;

  /// 自持的焦点节点。
  ///
  /// `InkWell` 不传 `focusNode` 时用的是它内部私有的那个，外面拿不到句柄；
  /// 而鼠标移入时需要主动 `requestFocus()`，所以这里自己建一个兜底。
  final FocusNode _ownNode = FocusNode(debugLabel: 'player-sheet-tile');

  FocusNode get _node => widget.focusNode ?? _ownNode;

  @override
  void dispose() {
    _ownNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    final ring = _focused && playerSheetTvSemantics(context);
    return AnimatedContainer(
      duration: ImmersiveTokens.focusDuration,
      curve: ImmersiveTokens.focusCurve,
      margin: const EdgeInsets.symmetric(vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(ImmersiveTokens.radiusButton),
        border: Border.all(
          color: ring ? ImmersiveTokens.focusRing(accent) : Colors.transparent,
          width: ImmersiveTokens.ringWidth,
        ),
        boxShadow: ring ? ImmersiveTokens.focusShadow(accent) : null,
      ),
      child: MouseRegion(
        // 桌面端鼠标移入即接管焦点：InkWell 不会因为悬停而聚焦，没有这一层时
        // 焦点环只能靠方向键移动，鼠标指到哪一行绿框都还停在原处。
        onEnter: (_) {
          if (!widget.enabled || !mounted) return;
          if (!_node.hasFocus) _node.requestFocus();
        },
        child: InkWell(
          focusNode: _node,
          autofocus: widget.autofocus,
          canRequestFocus: widget.enabled,
          onFocusChange: (value) {
            if (mounted) setState(() => _focused = value);
          },
          borderRadius: BorderRadius.circular(ImmersiveTokens.radiusButton),
          onTap: widget.enabled ? widget.onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            child: Row(
              children: [
                widget.leading,
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(widget.title),
                      if (widget.subtitle != null)
                        Text(
                          widget.subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                if (widget.trailing != null) widget.trailing!,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 面板里的开关行：鼠标移入即接管焦点。
///
/// 与 [PlayerSheetTile] 同一套悬停规则 —— `SwitchListTile` 自己也不会因为悬停而
/// 聚焦，不包一层的话，桌面端鼠标指到开关上时焦点环还停在上一个条目。
class PlayerSheetSwitchTile extends StatefulWidget {
  const PlayerSheetSwitchTile({
    super.key,
    required this.value,
    required this.onChanged,
    required this.title,
    this.subtitle,
    this.secondary,
    this.contentPadding = EdgeInsets.zero,
  });

  final bool value;
  final ValueChanged<bool> onChanged;
  final Widget title;
  final Widget? subtitle;
  final Widget? secondary;
  final EdgeInsetsGeometry? contentPadding;

  @override
  State<PlayerSheetSwitchTile> createState() => _PlayerSheetSwitchTileState();
}

class _PlayerSheetSwitchTileState extends State<PlayerSheetSwitchTile> {
  final FocusNode _node = FocusNode(debugLabel: 'player-sheet-switch');

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) {
        if (!mounted || _node.hasFocus) return;
        _node.requestFocus();
      },
      child: SwitchListTile.adaptive(
        focusNode: _node,
        contentPadding: widget.contentPadding,
        value: widget.value,
        onChanged: widget.onChanged,
        secondary: widget.secondary,
        title: widget.title,
        subtitle: widget.subtitle,
      ),
    );
  }
}

/// 面板外框：标题 + 内容 + 返回键关闭 + 首项聚焦。
class _PlayerSheetFrame extends StatefulWidget {
  const _PlayerSheetFrame({
    required this.title,
    required this.builder,
    required this.autofocusFirst,
  });

  final String title;
  final WidgetBuilder builder;
  final bool autofocusFirst;

  @override
  State<_PlayerSheetFrame> createState() => _PlayerSheetFrameState();
}

class _PlayerSheetFrameState extends State<_PlayerSheetFrame> {
  final FocusNode _node = FocusNode(debugLabel: 'player-sheet');
  Timer? _focusRetry;

  @override
  void initState() {
    super.initState();
    if (widget.autofocusFirst) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _focusFirstItem();
        // 从聚合菜单直接进入二级面板时，上一个面板退场会在转场末尾清掉焦点：
        // 在转场期间持续补焦，直到焦点真正落到当前面板内（或到达重试上限）。
        _focusRetry?.cancel();
        var attempts = 0;
        _focusRetry = Timer.periodic(const Duration(milliseconds: 80), (t) {
          attempts++;
          final route = ModalRoute.of(context);
          final animation = route?.animation;
          final closing =
              animation != null &&
              (animation.status == AnimationStatus.reverse ||
                  animation.status == AnimationStatus.dismissed);
          final hasFocused = _node.traversalDescendants.any(
            (n) => n.hasPrimaryFocus,
          );
          if (!mounted ||
              hasFocused ||
              attempts >= 10 ||
              closing ||
              (route != null && !route.isCurrent)) {
            t.cancel();
            _focusRetry = null;
            return;
          }
          _focusFirstItem();
        });
      });
    }
  }

  @override
  void dispose() {
    _focusRetry?.cancel();
    _node.dispose();
    super.dispose();
  }

  /// 焦点落到面板里第一个可遍历的控件上，遥控器按 OK 就能直接进第一项。
  void _focusFirstItem() {
    if (!mounted) return;
    for (final node in _node.traversalDescendants) {
      node.requestFocus();
      return;
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // 返回键逐层关闭：面板自己吃掉，不让它冒泡到播放器的退出逻辑。
    if (tvIntentOf(event.logicalKey, tvSemantics: true) == TvIntent.back) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Focus(
      focusNode: _node,
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: SafeArea(
        child: ConstrainedBox(
          // 小窗只有 480×292：面板必须限高，内容超出的自己滚动。
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.92,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.title, style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                Flexible(child: widget.builder(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
