/// Work card used in the follow-center list.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../services/follow_center/follow_book.dart';
import '../../../services/follow_center/follow_episode_rules.dart';
import 'follow_format.dart';
import 'follow_theme.dart';
import 'follow_widgets.dart';

/// A single followed work with progress metrics and the primary action.
class FollowWorkCard extends StatelessWidget {
  const FollowWorkCard({
    super.key,
    required this.summary,
    required this.groupName,
    required this.multiSelect,
    required this.selected,
    required this.saving,
    required this.opening,
    required this.autofocusFirst,
    required this.onContinue,
    required this.onOpenEpisodes,
    required this.onMove,
    required this.onToggleSelect,
  });

  final FollowWorkSummary summary;
  final String? groupName;
  final bool multiSelect;
  final bool selected;
  final bool saving;
  final bool opening;
  final bool autofocusFirst;
  final VoidCallback onContinue;
  final VoidCallback onOpenEpisodes;
  final VoidCallback onMove;
  final VoidCallback onToggleSelect;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final work = summary.work;
    final target = summary.target;
    final primaryEnabled = !opening && (target.canOpen || target.needsChoice);
    final String primaryLabel;
    if (opening) {
      primaryLabel = '打开中…';
    } else if (target.canOpen) {
      primaryLabel = target.message;
    } else if (target.needsChoice) {
      primaryLabel = '选择剧集';
    } else if (target.kind == FollowContinueKind.caughtUp) {
      primaryLabel = '已追平';
    } else {
      primaryLabel = '已完结';
    }
    final FollowGlyph primaryGlyph;
    if (target.canOpen) {
      primaryGlyph = FollowGlyph.play;
    } else if (target.needsChoice) {
      primaryGlyph = FollowGlyph.list;
    } else {
      primaryGlyph = FollowGlyph.checkCircle;
    }

    final String lastSeenText;
    if (summary.lastSeen != null) {
      final label = summary.lastSeen!.label;
      if (summary.lastSeenIsProgress) {
        final percent = followProgressPercent(
          summary.lastSeen!.positionMs,
          summary.lastSeen!.durationMs,
        );
        lastSeenText = '$label · $percent%';
      } else {
        lastSeenText = label;
      }
    } else if (summary.lastSeenAmbiguous) {
      lastSeenText = '多条进度';
    } else if (summary.watchedCount == 0 &&
        summary.progressCandidates.isEmpty) {
      lastSeenText = '尚未观看';
    } else {
      lastSeenText = '未知';
    }

    final availableText = summary.availableUpTo?.label ?? '—';
    final unwatchedText = summary.unwatchedCount == null
        ? '—'
        : '${summary.unwatchedCount} 集';
    final totalText = summary.countsReliable
        ? '${summary.trustedRegular.length}'
        : '—';
    final double? fraction =
        summary.countsReliable && summary.trustedRegular.isNotEmpty
        ? summary.watchedCount / summary.trustedRegular.length
        : null;

    final badges = <Widget>[
      FollowBadge(
        label: summary.effectiveStatus.label,
        color: _statusColor(p, summary.effectiveStatus),
      ),
      if (summary.caughtUp)
        FollowBadge(label: '已追平', color: p.accent, icon: FollowGlyph.check),
      if (summary.endedReliably)
        FollowBadge(label: '已完结', color: p.info, icon: FollowGlyph.checkCircle),
      if (summary.autoArchived) FollowBadge(label: '自动归档', color: p.accent),
      if (summary.regularUntrusted.isNotEmpty)
        FollowBadge(
          label: '有 ${summary.regularUntrusted.length} 集身份待确认',
          color: p.warning,
          icon: FollowGlyph.alert,
        ),
      if (groupName != null)
        FollowBadge(
          label: groupName!,
          color: p.textMuted,
          icon: FollowGlyph.folder,
        ),
    ];

    final content = Container(
      padding: EdgeInsets.all(ui.narrow ? 14 : 18),
      decoration: BoxDecoration(
        color: p.surfaceRaised.withValues(alpha: p.isDark ? 0.94 : 0.97),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: selected ? p.accent : p.outline,
          width: selected ? 2.0 : 1.2,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: p.shadow.withValues(alpha: p.isDark ? 0.32 : 0.10),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (multiSelect) ...<Widget>[
                Container(
                  width: 24,
                  height: 24,
                  margin: const EdgeInsets.only(top: 1),
                  decoration: BoxDecoration(
                    color: selected ? p.accent : p.inputBackground,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: selected ? p.accent : p.outlineStrong,
                      width: 1.6,
                    ),
                  ),
                  child: selected
                      ? FollowGlyphView(
                          glyph: FollowGlyph.check,
                          color: p.onAccent,
                          size: 16,
                          strokeWidth: 2.2,
                        )
                      : null,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      work.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: followTextStyle(
                        size: ui.fs(16.5),
                        weight: FontWeight.w700,
                        color: p.text,
                        height: 1.3,
                        title: true,
                      ),
                    ),
                    if (work.subtitle != null &&
                        work.subtitle!.trim().isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        work.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: followTextStyle(
                          size: ui.fs(12),
                          color: p.textMuted,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: ui.narrow ? 132 : 190),
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  runSpacing: 6,
                  children: badges,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                child: _Metric(
                  label: '上次看到',
                  value: lastSeenText,
                  highlight: summary.lastSeenIsProgress,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _Metric(label: '可看至', value: availableText),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _Metric(
                  label: '未看',
                  value: unwatchedText,
                  warning: summary.unwatchedCount == null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(child: FollowProgressBar(fraction: fraction)),
              const SizedBox(width: 10),
              Text(
                '已看 ${summary.watchedCount}/$totalText',
                style: followTextStyle(
                  size: ui.fs(11.5),
                  weight: FontWeight.w600,
                  color: p.textMuted,
                  height: 1.2,
                ),
              ),
            ],
          ),
          if (target.needsChoice) ...<Widget>[
            const SizedBox(height: 9),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: FollowGlyphView(
                    glyph: FollowGlyph.alert,
                    color: p.warning,
                    size: 14,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    target.message,
                    style: followTextStyle(
                      size: ui.fs(11.5),
                      weight: FontWeight.w500,
                      color: p.warning,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ] else if (target.isFinished) ...<Widget>[
            const SizedBox(height: 9),
            Text(
              target.message,
              style: followTextStyle(
                size: ui.fs(11.5),
                weight: FontWeight.w500,
                color: p.textMuted,
                height: 1.4,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              FollowButton(
                key: ValueKey<String>('follow-continue-${work.id}'),
                label: primaryLabel,
                glyph: primaryGlyph,
                variant: FollowButtonVariant.primary,
                onPressed: primaryEnabled ? onContinue : null,
                autofocus: !multiSelect && autofocusFirst && primaryEnabled,
              ),
              FollowButton(
                key: ValueKey<String>('follow-episodes-${work.id}'),
                label: '剧集',
                glyph: FollowGlyph.list,
                variant: FollowButtonVariant.secondary,
                onPressed: onOpenEpisodes,
                autofocus: !multiSelect && autofocusFirst && !primaryEnabled,
              ),
              FollowButton(
                key: ValueKey<String>('follow-move-${work.id}'),
                label: '分组',
                glyph: FollowGlyph.folder,
                variant: FollowButtonVariant.ghost,
                onPressed: onMove,
              ),
              if (saving)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    '保存中…',
                    style: followTextStyle(
                      size: ui.fs(11.5),
                      weight: FontWeight.w600,
                      color: p.accent,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );

    if (!multiSelect) return content;

    return Semantics(
      button: true,
      selected: selected,
      label: '${work.title}，${selected ? '已选' : '未选'}',
      child: FocusableActionDetector(
        autofocus: autofocusFirst,
        mouseCursor: SystemMouseCursors.click,
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              onToggleSelect();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggleSelect,
          child: content,
        ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.label,
    required this.value,
    this.highlight = false,
    this.warning = false,
  });

  final String label;
  final String value;
  final bool highlight;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final valueColor = warning ? p.warning : (highlight ? p.accent : p.text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          label,
          style: followTextStyle(
            size: ui.fs(11),
            weight: FontWeight.w500,
            color: p.textFaint,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: followTextStyle(
            size: ui.fs(13),
            weight: FontWeight.w700,
            color: valueColor,
            height: 1.3,
          ),
        ),
      ],
    );
  }
}

Color _statusColor(FollowPalette p, FollowStatus status) {
  return switch (status) {
    FollowStatus.watching => p.accent,
    FollowStatus.wantToWatch => p.info,
    FollowStatus.completed => p.accent,
    FollowStatus.dropped => p.textMuted,
  };
}
