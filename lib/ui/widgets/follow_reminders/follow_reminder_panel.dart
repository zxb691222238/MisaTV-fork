/// Reminder subscription UI for MISA-04-02 (B).
///
/// Widgets-only (no Material dependency). All state is passed in by the host
/// page; this widget never calls platform notification APIs itself.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../services/follow_center/follow_catalog.dart';
import '../../../services/follow_reminders/follow_reminder_models.dart';

/// One work row offered for manual update subscription. Works without any
/// schedule can still be subscribed.
class FollowReminderWorkOption {
  const FollowReminderWorkOption({
    required this.workId,
    required this.title,
    this.hasSchedule = false,
  });

  final String workId;
  final String title;
  final bool hasSchedule;
}

class FollowReminderPanel extends StatelessWidget {
  const FollowReminderPanel({
    super.key,
    required this.scope,
    required this.settings,
    required this.subscriptions,
    required this.works,
    required this.permission,
    required this.hint,
    required this.pending,
    required this.deliveredCount,
    required this.kidsMode,
    required this.onToggleEnabled,
    required this.onToggleSubscription,
    required this.onToggleQuiet,
    required this.onDeliverNow,
    required this.onOpenItem,
    this.deliveryMessage = '',
  });

  final String scope;
  final FollowReminderScopeSettings settings;
  final List<FollowReminderSubscription> subscriptions;
  final List<FollowReminderWorkOption> works;
  final FollowNotificationPermission permission;
  final FollowReminderHint hint;
  final List<FollowReminderItem> pending;
  final int deliveredCount;
  final bool kidsMode;
  final VoidCallback onToggleEnabled;
  final ValueChanged<String> onToggleSubscription;
  final VoidCallback onToggleQuiet;
  final VoidCallback onDeliverNow;
  final ValueChanged<FollowReminderItem> onOpenItem;
  final String deliveryMessage;

  bool _subscribed(String workId) =>
      subscriptions.any((sub) => sub.workId == workId);

  @override
  Widget build(BuildContext context) {
    final dark = MediaQuery.platformBrightnessOf(context) == Brightness.dark;
    final bg = dark ? const Color(0xFF15181D) : const Color(0xFFF7F8FA);
    final card = dark ? const Color(0xFF1E232B) : const Color(0xFFFFFFFF);
    final fg = dark ? const Color(0xFFF2F4F7) : const Color(0xFF1A1D22);
    final muted = dark ? const Color(0xFF9AA3B2) : const Color(0xFF5C6470);
    final accent = dark ? const Color(0xFF7FB4FF) : const Color(0xFF2F6FED);
    final border = dark ? const Color(0xFF2C3440) : const Color(0xFFDCE1E8);

    TextStyle style(double size, {FontWeight weight = FontWeight.w500}) =>
        TextStyle(fontSize: size, fontWeight: weight, color: fg, height: 1.35);

    return Container(
      key: const ValueKey<String>('follow-reminders-panel'),
      color: bg,
      padding: const EdgeInsets.all(16),
      child: ListView(
        children: <Widget>[
          Text('更新提醒', style: style(18, weight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            '本地提醒默认关闭；开启后只对已订阅作品的“可信新增剧集”提醒。',
            style: style(12).copyWith(color: muted),
          ),
          const SizedBox(height: 12),
          _TapRow(
            rowKey: 'follow-reminders-enabled',
            background: card,
            border: border,
            onTap: onToggleEnabled,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '本地提醒：${settings.enabled ? '已开启' : '已关闭'}',
                    style: style(14, weight: FontWeight.w600),
                  ),
                ),
                Text(
                  settings.enabled ? '关闭' : '开启',
                  style: style(
                    13,
                    weight: FontWeight.w600,
                  ).copyWith(color: accent),
                ),
              ],
            ),
          ),
          if (hint.kind != FollowReminderHintKind.none) ...<Widget>[
            const SizedBox(height: 8),
            Container(
              key: const ValueKey<String>('follow-reminders-hint'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: card,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: accent.withValues(alpha: 0.45)),
              ),
              child: Text(
                hint.message,
                style: style(
                  12,
                  weight: FontWeight.w600,
                ).copyWith(color: accent),
              ),
            ),
          ],
          const SizedBox(height: 8),
          _TapRow(
            rowKey: 'follow-reminders-quiet',
            background: card,
            border: border,
            onTap: onToggleQuiet,
            child: Text(
              '静默时段（23:00–07:00，跨午夜）：${settings.quietHours.enabled ? '已开启' : '未开启'}',
              style: style(13, weight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 16),
          Text('订阅作品更新', style: style(15, weight: FontWeight.w700)),
          const SizedBox(height: 6),
          if (works.isEmpty)
            Text('暂无可订阅的作品', style: style(12).copyWith(color: muted)),
          for (final work in works) ...<Widget>[
            const SizedBox(height: 6),
            _TapRow(
              rowKey: 'follow-reminder-sub-${work.workId}',
              background: card,
              border: border,
              onTap: () => onToggleSubscription(work.workId),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          kidsMode ? '已订阅作品' : work.title,
                          style: style(13, weight: FontWeight.w600),
                        ),
                        if (!work.hasSchedule)
                          Text(
                            '暂无排期 · 仍可订阅更新',
                            style: style(11).copyWith(color: muted),
                          ),
                      ],
                    ),
                  ),
                  Text(
                    _subscribed(work.workId) ? '已订阅' : '订阅',
                    style: style(13, weight: FontWeight.w600).copyWith(
                      color: _subscribed(work.workId) ? muted : accent,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '待发提醒：${pending.length} 条 · 已送达：$deliveredCount 条',
                  style: style(13, weight: FontWeight.w600),
                ),
              ),
              _TapRow(
                rowKey: 'follow-reminders-deliver',
                background: card,
                border: border,
                onTap: onDeliverNow,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Text(
                  '立即检查并发送',
                  style: style(
                    12,
                    weight: FontWeight.w600,
                  ).copyWith(color: accent),
                ),
              ),
            ],
          ),
          if (deliveryMessage.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              deliveryMessage,
              key: const ValueKey<String>('follow-reminders-delivery'),
              style: style(12, weight: FontWeight.w600).copyWith(color: muted),
            ),
          ],
          for (final item in pending) ...<Widget>[
            const SizedBox(height: 6),
            _TapRow(
              rowKey: 'follow-reminder-pending-${item.key}',
              background: card,
              border: border,
              onTap: () => onOpenItem(item),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(item.title, style: style(13, weight: FontWeight.w600)),
                  Text(
                    '${item.body} · ${_trustLabel(item.schedule.trust)}',
                    style: style(11).copyWith(color: muted),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _trustLabel(FollowScheduleTrust trust) => switch (trust) {
    FollowScheduleTrust.confirmed => '可信排期',
    FollowScheduleTrust.estimated => '预计排期',
    FollowScheduleTrust.none => '暂无排期（检测到新增）',
  };
}

class _TapRow extends StatefulWidget {
  const _TapRow({
    required this.rowKey,
    required this.background,
    required this.border,
    required this.onTap,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
  });

  final String rowKey;
  final Color background;
  final Color border;
  final VoidCallback onTap;
  final Widget child;
  final EdgeInsets padding;

  @override
  State<_TapRow> createState() => _TapRowState();
}

class _TapRowState extends State<_TapRow> {
  bool _focused = false;

  void _activate() => widget.onTap();

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      focusNode: FocusNode(debugLabel: widget.rowKey),
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _activate();
            return null;
          },
        ),
      },
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      child: GestureDetector(
        key: ValueKey<String>(widget.rowKey),
        behavior: HitTestBehavior.opaque,
        onTap: _activate,
        child: Container(
          padding: widget.padding,
          decoration: BoxDecoration(
            color: widget.background,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _focused ? const Color(0xFF2F6FED) : widget.border,
              width: _focused ? 2 : 1,
            ),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
