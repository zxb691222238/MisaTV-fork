import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/spider_dialog.dart';

/// 渲染蜘蛛原生配置对话框（视图树 → Flutter 组件），把点击 / 输入回传宿主。
///
/// aowu / wex 的配置中心是原生 Android 弹窗，桌面端由 stub 捕获视图树后经事件推过来；
/// 这里把 LinearLayout / TextView / EditText / Button 映射成对应组件，用户操作经
/// [SpiderDialogHost] 回传宿主，宿主的 `performClick()` / `setText()` 继续跑蜘蛛逻辑。
Future<bool> showSpiderDialog(
  BuildContext context,
  SpiderDialogEvent event,
  SpiderDialogHost host,
  Future<void> dismissed, {
  ValueListenable<Map<String, String>>? nodeTexts,
}) async {
  var closed = false;
  final navigator = Navigator.of(context, rootNavigator: true);
  Widget buildDialog(Map<String, String> text) => buildSpiderDialogView(
    event,
    host,
    onClose: () => host.cancel(event.id),
    showCloseButton: event.cancelable,
    nodeTexts: text,
  );

  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => nodeTexts == null
        ? buildDialog(const {})
        : ValueListenableBuilder(
            valueListenable: nodeTexts,
            builder: (_, text, _) => buildDialog(text),
          ),
  );
  unawaited(
    dismissed.then((_) {
      closed = true;
      if (navigator.mounted && route.isActive) navigator.removeRoute(route);
    }),
  );
  // Skip dialogs that the spider dismissed before they reached the front of the queue.
  await Future<void>.value();
  if (closed || !context.mounted || !navigator.mounted) return false;
  await navigator.push(route);
  if (!closed) await host.cancel(event.id);
  return true;
}

/// Builds the shared dialog body for a presenter that owns route dismissal itself.
Widget buildSpiderDialogView(
  SpiderDialogEvent event,
  SpiderDialogHost host, {
  Future<void> Function()? onClose,
  bool showCloseButton = true,
  Map<String, String> nodeTexts = const {},
}) => _SpiderDialogView(
  event: event,
  host: host,
  onClose: onClose,
  showCloseButton: showCloseButton,
  nodeTexts: nodeTexts,
);

class _SpiderDialogView extends StatelessWidget {
  const _SpiderDialogView({
    required this.event,
    required this.host,
    this.onClose,
    required this.showCloseButton,
    required this.nodeTexts,
  });

  final SpiderDialogEvent event;
  final SpiderDialogHost host;
  final Future<void> Function()? onClose;
  final bool showCloseButton;
  final Map<String, String> nodeTexts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final background =
        DialogTheme.of(context).backgroundColor ??
        theme.colorScheme.surfaceContainerHigh;
    final content = event.image.isNotEmpty
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(10),
                child: Image.memory(
                  base64Decode(event.image),
                  width: 250,
                  height: 250,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.none,
                  gaplessPlayback: true,
                ),
              ),
              if (event.message.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(event.message, textAlign: TextAlign.center),
              ],
            ],
          )
        : (event.tree != null
              ? _buildNode(context, event.tree!, background)
              : (event.message.isEmpty
                    ? const SizedBox.shrink()
                    : Text(event.message)));
    final title = event.title.isEmpty
        ? (event.image.isNotEmpty ? '网盘扫码登录' : '')
        : event.title;
    return PopScope<Object?>(
      canPop: onClose == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && onClose != null && showCloseButton) {
          unawaited(onClose!());
        }
      },
      child: AlertDialog(
        backgroundColor: background,
        title: title.isEmpty && (onClose == null || !showCloseButton)
            ? null
            : Row(
                children: [
                  if (title.isNotEmpty) Expanded(child: Text(title)),
                  if (onClose != null && showCloseButton)
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () => unawaited(onClose!()),
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                ],
              ),
        content: SingleChildScrollView(child: content),
        actions: [
          for (final b in event.buttons)
            TextButton(
              onPressed: () async {
                // 对话框按钮（确定 / 取消）：回传后关闭本层；蜘蛛若再弹窗会作为新事件到来。
                await host.button(b.which);
                if (onClose == null && context.mounted) {
                  Navigator.of(context).maybePop();
                }
              },
              child: Text(b.text),
            ),
        ],
      ),
    );
  }

  Widget _buildNode(
    BuildContext context,
    SpiderDialogNode node,
    Color background,
  ) {
    final text = nodeTexts[node.id] ?? node.text;
    if (node.type == 'EditText') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextFormField(
          initialValue: node.text,
          decoration: InputDecoration(
            hintText: node.hint,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          maxLines: node.singleLine ? 1 : null,
          onChanged: (value) => host.input(node.id, value),
        ),
      );
    }

    // 开关（网盘开关 / 线路开关等）：文字 + Switch，切换回传宿主 setChecked。
    if (node.type == 'Switch' || node.type == 'CompoundButton') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (text.isNotEmpty) Flexible(child: Text(text)),
            const SizedBox(width: 8),
            Switch(
              value: node.checked,
              onChanged: (value) => host.check(node.id, value),
            ),
          ],
        ),
      );
    }

    Widget child;
    if (node.isText) {
      child = Text(
        text.isEmpty ? node.hint : text,
        style: TextStyle(
          fontSize: node.size,
          color: _readableTextColor(context, Color(node.color), background),
        ),
      );
    } else {
      final children = [
        for (final c in node.children) _buildNode(context, c, background),
      ];
      child = node.orientation == 0
          ? Row(mainAxisSize: MainAxisSize.min, children: children)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            );
    }

    if (!node.clickable) return child;
    return InkWell(
      onTap: () => host.click(node.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: child,
      ),
    );
  }

  Color _readableTextColor(
    BuildContext context,
    Color color,
    Color background,
  ) {
    final foreground = Color.alphaBlend(color, background).computeLuminance();
    final surface = background.computeLuminance();
    final contrast = foreground > surface
        ? (foreground + 0.05) / (surface + 0.05)
        : (surface + 0.05) / (foreground + 0.05);
    return contrast >= 4.5 ? color : Theme.of(context).colorScheme.onSurface;
  }
}
