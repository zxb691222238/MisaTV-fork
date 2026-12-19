import 'package:material_ui/material_ui.dart';

import 'immersive_picker.dart';
import 'immersive_tokens.dart';
import 'immersive_widgets.dart';

/// 大屏 / TV 设置页的条目模型。
///
/// 设置页有二十多个分区、几十个条目，如果照桌面那套「一个巨大的 build 方法」
/// 再写一遍，TV 版会变成第二份两千行的东西。这里把每个条目压缩成一句声明：
/// 当前值怎么读、怎么写、点击后弹什么。页面只负责把声明渲染成可聚焦的行。
sealed class TvItem {
  const TvItem({required this.icon, required this.title, this.hint});

  final IconData icon;
  final String title;

  /// 副标题：说明这个开关是干什么的。
  final String? hint;
}

/// 开关：OK 键直接翻转，不进弹窗。
class TvSwitchItem extends TvItem {
  const TvSwitchItem({
    required super.icon,
    required super.title,
    super.hint,
    required this.read,
    required this.write,
    this.run,
  });

  final bool Function() read;
  final void Function(bool) write;

  /// 需要 `BuildContext` 的开关（例如内容过滤关闭时要弹密码框）。
  /// 给了就优先于 [write]。
  final Future<void> Function(BuildContext context, bool value)? run;
}

/// 单选：OK 打开可聚焦的列表弹窗（[showImmersivePicker]）。
class TvChoiceItem<T> extends TvItem {
  const TvChoiceItem({
    required super.icon,
    required super.title,
    super.hint,
    required this.read,
    required this.write,
    required this.options,
  });

  final T Function() read;
  final void Function(T) write;
  final List<({String label, T value})> options;

  /// 当前值对应的显示名。
  String currentLabel() {
    final current = read();
    for (final option in options) {
      if (option.value == current) return option.label;
    }
    return '';
  }

  /// 打开选择器并写回。
  ///
  /// 泛型 [T] 只在这个方法里出现：行渲染是通过**未实例化**的 [TvChoiceItem]
  /// 拿到本对象的，直接读 `write` 会把它当成 `void Function(dynamic)`，而实际的
  /// `void Function(T)` 不是它的子类型（参数逆变），运行时直接抛 TypeError。
  Future<void> pick(BuildContext context) async {
    final picked = await showImmersivePicker<T>(
      context,
      title: title,
      options: options,
      selected: read(),
    );
    if (picked == null) return;
    write(picked);
  }
}

/// 步进：左右键加减，按住可连续变化。
class TvStepItem extends TvItem {
  const TvStepItem({
    required super.icon,
    required super.title,
    super.hint,
    required this.read,
    required this.write,
    required this.min,
    required this.max,
    required this.fmt,
    this.step = 1,
  });

  final num Function() read;
  final void Function(num) write;
  final num min;
  final num max;
  final num step;
  final String Function(num) fmt;
}

/// 文本：OK 打开输入弹窗。
class TvTextItem extends TvItem {
  const TvTextItem({
    required super.icon,
    required super.title,
    super.hint,
    required this.read,
    required this.write,
    this.obscure = false,
  });

  final String Function() read;
  final void Function(String) write;

  /// 密钥 / 令牌类输入：弹窗里用密码框显示。
  final bool obscure;
}

/// 动作：OK 执行一段逻辑（打开弹窗、跳转、清理数据…）。
class TvActionItem extends TvItem {
  const TvActionItem({
    required super.icon,
    required super.title,
    super.hint,
    required this.run,
    this.enabled,
    this.destructive = false,
  });

  final Future<void> Function(BuildContext context) run;

  /// 返回 false 时置灰且不响应（没有可操作对象时避免给一个按了没反应的入口）。
  final bool Function()? enabled;

  /// 危险操作（清空数据等）：标题用警示色。
  final bool destructive;
}

/// 只读信息：没有交互，只展示当前值。
class TvInfoItem extends TvItem {
  const TvInfoItem({
    required super.icon,
    required super.title,
    super.hint,
    required this.value,
  });

  final String Function() value;
}

/// 一个分类：标题 + 若干条目。
class TvGroup {
  const TvGroup({required this.title, required this.icon, required this.items});

  final String title;
  final IconData icon;
  final List<TvItem> items;
}

/// 把一个 [TvItem] 渲染成可聚焦的行。
class TvItemRow extends StatelessWidget {
  const TvItemRow({super.key, required this.item, this.focusNode});

  final TvItem item;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final current = item;
    // 用 is 链而不是 switch 解构：泛型条目（TvChoiceItem）一旦被解构到
    // 未实例化的类型上，逆变的函数字段会在运行时抛 TypeError。
    if (current is TvSwitchItem) {
      return TvSettingRow(
        focusNode: focusNode,
        icon: current.icon,
        title: current.title,
        hint: current.hint,
        value: current.read() ? '已开启' : '已关闭',
        trailing: _TvSwitchMark(on: current.read()),
        onTap: () {
          final next = !current.read();
          final run = current.run;
          if (run != null) {
            run(context, next);
          } else {
            current.write(next);
          }
        },
      );
    }
    if (current is TvChoiceItem) {
      return TvSettingRow(
        focusNode: focusNode,
        icon: current.icon,
        title: current.title,
        hint: current.hint,
        value: current.currentLabel(),
        onTap: () => current.pick(context),
      );
    }
    if (current is TvStepItem) {
      return TvSettingRow(
        focusNode: focusNode,
        icon: current.icon,
        title: current.title,
        hint: current.hint,
        value: current.fmt(current.read()),
        onHorizontalStep: (direction) {
          final next = (current.read() + current.step * direction).clamp(
            current.min,
            current.max,
          );
          if (next != current.read()) current.write(next);
          return true;
        },
      );
    }
    if (current is TvTextItem) {
      return TvSettingRow(
        focusNode: focusNode,
        icon: current.icon,
        title: current.title,
        hint: current.hint,
        value: _mask(current.read(), current.obscure),
        onTap: () async {
          final text = await showImmersiveTextInput(
            context,
            title: current.title,
            initial: current.read(),
            obscure: current.obscure,
          );
          if (text == null) return;
          current.write(text.trim());
        },
      );
    }
    if (current is TvActionItem) {
      return TvSettingRow(
        focusNode: focusNode,
        icon: current.icon,
        title: current.title,
        hint: current.hint,
        destructive: current.destructive,
        enabled: current.enabled?.call() ?? true,
        onTap: () => current.run(context),
      );
    }
    final info = current as TvInfoItem;
    return TvSettingRow(
      focusNode: focusNode,
      icon: info.icon,
      title: info.title,
      hint: info.hint,
      value: info.value(),
      onTap: () {},
    );
  }

  static String _mask(String value, bool obscure) {
    if (value.isEmpty) return '未设置';
    if (!obscure) return value;
    final tail = value.length <= 4 ? '' : value.substring(value.length - 4);
    return '••••$tail';
  }
}

/// 分类卡片：标题 + 状态 + 若干条目行。
///
/// 功能页用它把几个分类平铺在一条长列表里；设置页则是「顶部胶囊选分类 +
/// 只显示当前分类」，两者共用同一套行。
/// 顶部分类胶囊：遥控器左右键在胶囊间移动，确定键切换分类。
///
/// 设置页与功能页共用：两页都是「先选分类、再看条目」，默认只展开当前分类。
class TvCategoryPill extends StatelessWidget {
  const TvCategoryPill({
    super.key,
    required this.group,
    required this.selected,
    required this.onTap,
  });

  final TvGroup group;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ImmersiveFocusable(
      onTap: onTap,
      builder: (context, active) => AnimatedContainer(
        duration: ImmersiveTokens.focusDuration,
        curve: ImmersiveTokens.focusCurve,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        decoration: BoxDecoration(
          color: selected
              ? theme.colorScheme.primary.withValues(alpha: 0.18)
              : (active ? Colors.white.withValues(alpha: 0.10) : null),
          borderRadius: BorderRadius.circular(ImmersiveTokens.radiusButton),
          border: Border.all(
            color: active
                ? ImmersiveTokens.focusRing(theme.colorScheme.primary)
                : Colors.transparent,
            width: active ? ImmersiveTokens.ringWidth : 1,
          ),
          boxShadow: active
              ? ImmersiveTokens.focusShadow(theme.colorScheme.primary)
              : const <BoxShadow>[],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              group.icon,
              size: 20,
              color: selected
                  ? theme.colorScheme.primary
                  : Colors.white.withValues(alpha: active ? 0.96 : 0.58),
            ),
            const SizedBox(width: 9),
            Text(
              group.title,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected
                    ? theme.colorScheme.primary
                    : Colors.white.withValues(alpha: active ? 0.96 : 0.62),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class TvGroupCard extends StatelessWidget {
  const TvGroupCard({super.key, required this.group, this.status});

  final TvGroup group;
  final String? status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
          child: Row(
            children: [
              Icon(group.icon, size: 22, color: theme.colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  group.title,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (status != null)
                Text(
                  status!,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
            ],
          ),
        ),
        for (final item in group.items)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TvItemRow(item: item),
          ),
        const SizedBox(height: 18),
      ],
    );
  }
}

/// 设置行：图标 + 标题 / 说明 + 右侧当前值，遥控器 OK 激活。
///
/// 刻意不用 `PlayerSheetTile`：它内部 `InkWell` 自建 FocusNode，方向键会多跳
/// 一层，遥控器上表现为「按一次下键跳两行」。
class TvSettingRow extends StatelessWidget {
  const TvSettingRow({
    super.key,
    required this.icon,
    required this.title,
    this.hint,
    this.value,
    this.trailing,
    this.onTap,
    this.onHorizontalStep,
    this.focusNode,
    this.destructive = false,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? hint;
  final String? value;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// 左右键步进：返回 true 表示吃掉了按键。
  final bool Function(int direction)? onHorizontalStep;
  final FocusNode? focusNode;
  final bool destructive;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = destructive
        ? theme.colorScheme.error
        : theme.colorScheme.primary;
    return Opacity(
      opacity: enabled ? 1 : 0.42,
      child: ImmersiveFocusable(
        focusNode: focusNode,
        onHorizontalStep: onHorizontalStep,
        onTap: enabled ? (onTap ?? () {}) : () {},
        builder: (context, active) => AnimatedContainer(
          duration: ImmersiveTokens.focusDuration,
          curve: ImmersiveTokens.focusCurve,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          decoration: BoxDecoration(
            color: active
                ? accent.withValues(alpha: 0.16)
                : Colors.white.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(ImmersiveTokens.radiusButton),
            border: Border.all(
              color: active
                  ? ImmersiveTokens.focusRing(accent)
                  : ImmersiveTokens.stroke,
              width: active ? ImmersiveTokens.ringWidth : 1,
            ),
            boxShadow: active
                ? ImmersiveTokens.focusShadow(accent)
                : const <BoxShadow>[],
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 22,
                color: destructive
                    ? accent
                    : theme.colorScheme.onSurface.withValues(alpha: 0.72),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: destructive ? accent : null,
                      ),
                    ),
                    if (hint != null && hint!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          hint!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: 0.58,
                            ),
                            height: 1.35,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (value != null && value!.isNotEmpty) ...[
                const SizedBox(width: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    value!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.78,
                      ),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (trailing != null) ...[const SizedBox(width: 10), trailing!],
            ],
          ),
        ),
      ),
    );
  }
}

/// 开关行的右侧指示：自绘而不是真的 `Switch`，避免多出一个可聚焦子控件。
class _TvSwitchMark extends StatelessWidget {
  const _TvSwitchMark({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedContainer(
      duration: ImmersiveTokens.focusDuration,
      width: 44,
      height: 24,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: on
            ? theme.colorScheme.primary
            : Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(ImmersiveTokens.radiusPill),
      ),
      child: Align(
        alignment: on ? Alignment.centerRight : Alignment.centerLeft,
        child: const DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
          ),
          child: SizedBox(width: 18, height: 18),
        ),
      ),
    );
  }
}

/// 文本输入弹窗：焦点落在输入框上，直接打字。
///
/// 遥控器上靠系统软键盘输入；桌面端直接用物理键盘。
Future<String?> showImmersiveTextInput(
  BuildContext context, {
  required String title,
  String initial = '',
  bool obscure = false,
}) {
  final controller = TextEditingController(text: initial);
  final theme = Theme.of(context);
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => Theme(
      data: theme,
      child: AlertDialog(
        backgroundColor: ImmersiveTokens.surface1,
        title: Text(title),
        content: SizedBox(
          width: 520,
          child: TextField(
            controller: controller,
            autofocus: true,
            obscureText: obscure,
            onSubmitted: (text) => Navigator.of(dialogContext).pop(text),
          ),
        ),
        actions: [
          TvDialogButton(
            label: '取消',
            onTap: () => Navigator.of(dialogContext).pop(),
          ),
          TvDialogButton(
            label: '保存',
            primary: true,
            onTap: () => Navigator.of(dialogContext).pop(controller.text),
          ),
        ],
      ),
    ),
  ).whenComplete(controller.dispose);
}

/// 确认弹窗：两个可聚焦按钮，默认焦点落在「取消」上。
///
/// 破坏性操作（清空历史等）默认焦点必须在取消上——遥控器没有鼠标的「再想想」，
/// 误触一次就是数据没了。
Future<bool> showImmersiveConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = '确认',
  String cancelLabel = '取消',
  bool destructive = false,
}) {
  final theme = Theme.of(context);
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => Theme(
      data: theme,
      child: AlertDialog(
        backgroundColor: ImmersiveTokens.surface1,
        title: Text(title),
        content: Text(message),
        actions: [
          TvDialogButton(
            label: cancelLabel,
            autofocus: true,
            onTap: () => Navigator.of(dialogContext).pop(false),
          ),
          TvDialogButton(
            label: confirmLabel,
            primary: true,
            destructive: destructive,
            onTap: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    ),
  ).then((value) => value ?? false);
}

/// 弹窗按钮：可聚焦，遥控器方向键能在两个按钮间移动。
class TvDialogButton extends StatelessWidget {
  const TvDialogButton({
    super.key,
    required this.label,
    required this.onTap,
    this.primary = false,
    this.destructive = false,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool primary;
  final bool destructive;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = destructive
        ? theme.colorScheme.error
        : theme.colorScheme.primary;
    return ImmersiveFocusable(
      autofocus: autofocus,
      onTap: onTap,
      builder: (context, active) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
        decoration: BoxDecoration(
          color: primary
              ? accent.withValues(alpha: active ? 0.9 : 0.7)
              : (active
                    ? Colors.white.withValues(alpha: 0.12)
                    : Colors.transparent),
          borderRadius: BorderRadius.circular(ImmersiveTokens.radiusButton),
          border: Border.all(
            color: active
                ? ImmersiveTokens.focusRing(accent)
                : ImmersiveTokens.stroke,
            width: active ? ImmersiveTokens.ringWidth : 1,
          ),
        ),
        child: Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: primary ? Colors.black : null,
          ),
        ),
      ),
    );
  }
}
