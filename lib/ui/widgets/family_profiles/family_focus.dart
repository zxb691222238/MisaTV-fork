// 04A 界面共用：键盘 / 遥控器可激活的焦点容器。
//
// 不用 InkWell 的隐式键盘行为，显式把 Enter、空格、遥控器确认映射到
// ActivateIntent，保证普通窗口、键盘和 TV 遥控器走同一条路径。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 可聚焦、可激活的透明交互层。
class FamilyFocusAction extends StatefulWidget {
  const FamilyFocusAction({
    super.key,
    required this.onActivate,
    required this.builder,
    this.autofocus = false,
    this.enabled = true,
    this.onFocusChange,
  });

  final VoidCallback? onActivate;
  final Widget Function(BuildContext context, bool focused) builder;
  final bool autofocus;
  final bool enabled;
  final ValueChanged<bool>? onFocusChange;

  @override
  State<FamilyFocusAction> createState() => _FamilyFocusActionState();
}

class _FamilyFocusActionState extends State<FamilyFocusAction> {
  bool _focused = false;
  late final FocusNode _node = FocusNode(debugLabel: 'family-focus-action');

  bool get _actionable => widget.enabled && widget.onActivate != null;

  @override
  void initState() {
    super.initState();
    _node.addListener(_onNodeFocusChanged);
  }

  @override
  void dispose() {
    _node.removeListener(_onNodeFocusChanged);
    _node.dispose();
    super.dispose();
  }

  /// 直接跟踪节点焦点：TV 与键盘始终绘制焦点框，不依赖 highlight 模式。
  void _onNodeFocusChanged() {
    final next = _node.hasFocus;
    if (next == _focused) return;
    setState(() => _focused = next);
    widget.onFocusChange?.call(next);
  }

  void _activate() {
    if (_actionable) widget.onActivate!.call();
  }

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      focusNode: _node,
      enabled: _actionable,
      autofocus: widget.autofocus,
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _activate();
            return null;
          },
        ),
      },
      child: MouseRegion(
        cursor: _actionable ? SystemMouseCursors.click : MouseCursor.defer,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _actionable ? _activate : null,
          child: widget.builder(context, _focused),
        ),
      ),
    );
  }
}
