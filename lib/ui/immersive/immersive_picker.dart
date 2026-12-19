import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'immersive_tokens.dart';
import 'immersive_widgets.dart';
import 'tv_keys.dart';

/// 沉浸 / TV 统一的选择器。
///
/// 替换 `PopupMenuButton`：后者在遥控器上根本拿不到焦点（子节点不是可聚焦控件），
/// 而且弹出层依赖鼠标悬停。这里改成「可聚焦按钮 + 对话框列表」：
/// 打开后焦点自动落在当前项，方向键上下移动，返回键关闭。
Future<T?> showImmersivePicker<T>(
  BuildContext context, {
  required String title,
  required List<({String label, T value})> options,
  T? selected,
}) {
  if (options.isEmpty) return Future<T?>.value();
  // 沉浸 / TV 页面本身已经套了 immersiveTheme，这里直接沿用当前主题，
  // 选择器因此也能在测试与普通页面里独立使用。
  final theme = Theme.of(context);
  var initial = options.indexWhere((option) => option.value == selected);
  if (initial < 0) initial = 0;

  return showDialog<T>(
    context: context,
    builder: (dialogContext) => Theme(
      data: theme,
      child: Focus(
        // 遥控器返回键（含手柄 B）关闭选择器；Esc 由对话框路由自己处理。
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final intent = tvIntentOf(event.logicalKey, tvSemantics: true);
          if (intent != TvIntent.back) return KeyEventResult.ignored;
          Navigator.of(dialogContext).maybePop();
          return KeyEventResult.handled;
        },
        child: Dialog(
          backgroundColor: ImmersiveTokens.surface1,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ImmersiveTokens.radiusSheet),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 22, 24, 12),
                  child: Text(
                    title,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    itemCount: options.length,
                    itemBuilder: (context, index) {
                      final option = options[index];
                      final isSelected = option.value == selected;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: ImmersiveFocusable(
                          autofocus: index == initial,
                          onTap: () =>
                              Navigator.of(dialogContext).pop(option.value),
                          builder: (context, active) => Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? theme.colorScheme.primary.withValues(
                                      alpha: 0.18,
                                    )
                                  : (isSelected
                                        ? Colors.white.withValues(alpha: 0.07)
                                        : Colors.transparent),
                              borderRadius: BorderRadius.circular(
                                ImmersiveTokens.radiusButton,
                              ),
                              border: Border.all(
                                color: active
                                    ? ImmersiveTokens.focusRing(
                                        theme.colorScheme.primary,
                                      )
                                    : Colors.transparent,
                                width: active ? ImmersiveTokens.ringWidth : 1,
                              ),
                              boxShadow: active
                                  ? ImmersiveTokens.focusShadow(
                                      theme.colorScheme.primary,
                                    )
                                  : const [],
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    option.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontWeight: isSelected
                                          ? FontWeight.w800
                                          : FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (isSelected)
                                  Icon(
                                    Icons.check_rounded,
                                    size: 20,
                                    color: theme.colorScheme.primary,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 14),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
