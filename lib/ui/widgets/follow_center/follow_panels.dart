/// Inline modal panels for the follow center: episode list, move sheet,
/// preferences, group editor and delete confirmation.
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../services/follow_center/follow_book.dart';
import '../../../services/follow_center/follow_episode_rules.dart';
import '../../../services/follow_center/follow_models.dart';
import 'follow_format.dart';
import 'follow_theme.dart';
import 'follow_widgets.dart';

/// Episode list panel with single-episode toggles, batch selection and
/// explicit playback choices.
class FollowEpisodesPanel extends StatelessWidget {
  const FollowEpisodesPanel({
    super.key,
    required this.summary,
    required this.saving,
    required this.selectionMode,
    required this.selectedEpisodeIds,
    required this.newEpisodeIds,
    required this.onClose,
    required this.onToggleBatchMode,
    required this.onToggleSelect,
    required this.onToggleEpisode,
    required this.onPlay,
    required this.onBatchMark,
    required this.onEnterDetail,
  });

  final FollowWorkSummary summary;
  final bool saving;
  final bool selectionMode;
  final Set<String> selectedEpisodeIds;
  final Set<String> newEpisodeIds;
  final VoidCallback onClose;
  final VoidCallback onToggleBatchMode;
  final ValueChanged<String> onToggleSelect;
  final ValueChanged<FollowEpisode> onToggleEpisode;
  final ValueChanged<FollowEpisode> onPlay;
  final ValueChanged<bool> onBatchMark;
  final VoidCallback onEnterDetail;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final work = summary.work;
    final hasRegular = summary.trustedRegular.isNotEmpty;
    final hasAny =
        summary.trustedRegular.isNotEmpty ||
        summary.regularUntrusted.isNotEmpty ||
        summary.specials.isNotEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    work.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: followTextStyle(
                      size: ui.fs(18),
                      weight: FontWeight.w800,
                      color: p.text,
                      height: 1.25,
                      title: true,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      FollowBadge(
                        label: summary.effectiveStatus.label,
                        color: p.accent,
                      ),
                      if (summary.caughtUp)
                        FollowBadge(label: '已追平', color: p.accent),
                      if (summary.endedReliably)
                        FollowBadge(label: '已完结', color: p.info),
                      if (summary.unwatchedCount != null)
                        Text(
                          '未看 ${summary.unwatchedCount} 集',
                          style: followTextStyle(
                            size: ui.fs(12),
                            weight: FontWeight.w600,
                            color: p.textMuted,
                          ),
                        ),
                      if (saving)
                        Text(
                          '保存中…',
                          style: followTextStyle(
                            size: ui.fs(12),
                            weight: FontWeight.w600,
                            color: p.accent,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (hasRegular)
              FollowButton(
                key: const ValueKey<String>('follow-episode-batch-toggle'),
                label: selectionMode ? '退出批量' : '批量选择',
                glyph: FollowGlyph.checkCircle,
                variant: selectionMode
                    ? FollowButtonVariant.tabSelected
                    : FollowButtonVariant.secondary,
                dense: true,
                onPressed: saving ? null : onToggleBatchMode,
              ),
            const SizedBox(width: 6),
            FollowButton(
              key: const ValueKey<String>('follow-episodes-close'),
              label: '关闭剧集面板',
              glyph: FollowGlyph.close,
              iconOnly: true,
              variant: FollowButtonVariant.ghost,
              autofocus: true,
              onPressed: onClose,
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: summary.target.needsChoice ? p.warningSoft : p.accentSoft,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: FollowGlyphView(
                  glyph: summary.target.needsChoice
                      ? FollowGlyph.alert
                      : FollowGlyph.play,
                  color: summary.target.needsChoice ? p.warning : p.accent,
                  size: 14,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  summary.target.message,
                  style: followTextStyle(
                    size: ui.fs(12),
                    weight: FontWeight.w600,
                    color: summary.target.needsChoice ? p.warning : p.accent,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Flexible(
          child: !hasAny
              ? SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '暂无可信剧集信息，可在详情页查看',
                        style: followTextStyle(
                          size: ui.fs(13),
                          color: p.textMuted,
                        ),
                      ),
                      const SizedBox(height: 10),
                      FollowButton(
                        key: const ValueKey<String>('follow-episodes-detail'),
                        label: '进入详情',
                        glyph: FollowGlyph.chevronRight,
                        variant: FollowButtonVariant.secondary,
                        onPressed: onEnterDetail,
                      ),
                    ],
                  ),
                )
              : SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      if (summary.trustedRegular.isNotEmpty) ...<Widget>[
                        _PanelSectionTitle(
                          label: '正片 · ${summary.trustedRegular.length} 集',
                        ),
                        const SizedBox(height: 6),
                        for (final episode
                            in summary.trustedRegular) ...<Widget>[
                          if (selectionMode)
                            _EpisodeSelectRow(
                              key: ValueKey<String>(
                                'follow-episode-select-${episode.id}',
                              ),
                              episode: episode,
                              selected: selectedEpisodeIds.contains(episode.id),
                              hasNewEvent: newEpisodeIds.contains(episode.id),
                              onTap: saving
                                  ? null
                                  : () => onToggleSelect(episode.id),
                            )
                          else
                            _EpisodeRow(
                              key: ValueKey<String>(
                                'follow-episode-row-${episode.id}',
                              ),
                              episode: episode,
                              toggleKey: ValueKey<String>(
                                'follow-episode-toggle-${episode.id}',
                              ),
                              playKey: ValueKey<String>(
                                'follow-episode-play-${episode.id}',
                              ),
                              canToggle: !saving,
                              canPlay: episode.id.trim().isNotEmpty,
                              hasNewEvent: newEpisodeIds.contains(episode.id),
                              onToggle: () => onToggleEpisode(episode),
                              onPlay: () => onPlay(episode),
                            ),
                          const SizedBox(height: 6),
                        ],
                      ],
                      if (summary.regularUntrusted.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 6),
                        _PanelSectionTitle(
                          label: '身份待确认 · ${summary.regularUntrusted.length} 集',
                          warning: true,
                        ),
                        const SizedBox(height: 6),
                        for (
                          var i = 0;
                          i < summary.regularUntrusted.length;
                          i++
                        ) ...<Widget>[
                          _EpisodeRow(
                            key: ValueKey<String>(
                              'follow-episode-untrusted-$i',
                            ),
                            episode: summary.regularUntrusted[i],
                            toggleKey: ValueKey<String>(
                              'follow-episode-untrusted-toggle-$i',
                            ),
                            playKey: ValueKey<String>(
                              'follow-episode-untrusted-play-$i',
                            ),
                            canToggle: false,
                            canPlay: summary.regularUntrusted[i].id
                                .trim()
                                .isNotEmpty,
                            untrusted: true,
                            hasNewEvent: false,
                            onToggle: null,
                            onPlay: () => onPlay(summary.regularUntrusted[i]),
                          ),
                          const SizedBox(height: 6),
                        ],
                      ],
                      if (summary.specials.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 6),
                        _PanelSectionTitle(
                          label: '特别篇 · ${summary.specials.length} 集',
                        ),
                        const SizedBox(height: 6),
                        for (
                          var i = 0;
                          i < summary.specials.length;
                          i++
                        ) ...<Widget>[
                          _EpisodeRow(
                            key: ValueKey<String>('follow-episode-special-$i'),
                            episode: summary.specials[i],
                            toggleKey: ValueKey<String>(
                              'follow-episode-special-toggle-$i',
                            ),
                            playKey: ValueKey<String>(
                              'follow-episode-special-play-$i',
                            ),
                            canToggle:
                                !saving &&
                                summary.specials[i].trusted &&
                                summary.specials[i].id.trim().isNotEmpty,
                            canPlay: summary.specials[i].id.trim().isNotEmpty,
                            special: true,
                            hasNewEvent: false,
                            onToggle: () =>
                                onToggleEpisode(summary.specials[i]),
                            onPlay: () => onPlay(summary.specials[i]),
                          ),
                          const SizedBox(height: 6),
                        ],
                      ],
                      const SizedBox(height: 4),
                      Text(
                        '特别篇不计入正片进度与更新；身份待确认的剧集不会自动续看。',
                        style: followTextStyle(
                          size: ui.fs(11),
                          color: p.textFaint,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
        if (selectionMode) ...<Widget>[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: p.surfaceRaised.withValues(alpha: 0.82),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: p.outline),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  '已选 ${selectedEpisodeIds.length} 集',
                  style: followTextStyle(
                    size: ui.fs(12.5),
                    weight: FontWeight.w700,
                    color: p.text,
                  ),
                ),
                FollowButton(
                  key: const ValueKey<String>('follow-batch-watched'),
                  label: '标为已看',
                  glyph: FollowGlyph.check,
                  variant: FollowButtonVariant.primary,
                  dense: true,
                  onPressed: saving || selectedEpisodeIds.isEmpty
                      ? null
                      : () => onBatchMark(true),
                ),
                FollowButton(
                  key: const ValueKey<String>('follow-batch-unwatched'),
                  label: '标为未看',
                  variant: FollowButtonVariant.secondary,
                  dense: true,
                  onPressed: saving || selectedEpisodeIds.isEmpty
                      ? null
                      : () => onBatchMark(false),
                ),
                FollowButton(
                  key: const ValueKey<String>('follow-batch-cancel'),
                  label: '取消',
                  variant: FollowButtonVariant.ghost,
                  dense: true,
                  onPressed: saving ? null : onToggleBatchMode,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    super.key,
    required this.episode,
    required this.toggleKey,
    required this.playKey,
    required this.canToggle,
    required this.canPlay,
    required this.hasNewEvent,
    required this.onToggle,
    required this.onPlay,
    this.untrusted = false,
    this.special = false,
  });

  final FollowEpisode episode;
  final Key toggleKey;
  final Key playKey;
  final bool canToggle;
  final bool canPlay;
  final bool hasNewEvent;
  final VoidCallback? onToggle;
  final VoidCallback onPlay;
  final bool untrusted;
  final bool special;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final watched = episode.watched == true;
    final partial =
        !watched &&
        episode.durationMs > 0 &&
        episode.positionMs > 0 &&
        episode.positionMs < episode.durationMs;
    final badges = <Widget>[
      if (special) FollowBadge(label: '特别篇', color: p.info),
      if (untrusted)
        FollowBadge(label: '身份待确认', color: p.warning, icon: FollowGlyph.alert),
      if (!untrusted && episode.order == null)
        FollowBadge(label: '顺序未知', color: p.warning),
      if (!episode.available) FollowBadge(label: '不可用', color: p.textMuted),
      if (!episode.available && episode.scheduledAt != null)
        FollowBadge(
          label: episode.estimated ? '预计' : '待上线',
          color: episode.estimated ? p.warning : p.info,
        ),
      if (hasNewEvent)
        FollowBadge(label: '上新', color: p.accent, icon: FollowGlyph.plus),
    ];
    final progressText = partial
        ? '看到 ${followProgressPercent(episode.positionMs, episode.durationMs)}%'
              ' · ${formatFollowDuration(episode.positionMs)} / '
              '${formatFollowDuration(episode.durationMs)}'
        : null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: p.surfaceRaised.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.outline),
      ),
      child: Row(
        children: <Widget>[
          FollowButton(
            key: toggleKey,
            label: watched ? '已看' : '未看',
            glyph: watched ? FollowGlyph.check : null,
            variant: watched
                ? FollowButtonVariant.primary
                : FollowButtonVariant.secondary,
            dense: true,
            semanticLabel:
                '${episode.label}：${watched ? '已看' : '未看'}，点击标记为${watched ? '未看' : '已看'}',
            onPressed: canToggle ? onToggle : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      episode.label.trim().isEmpty
                          ? (episode.id.trim().isEmpty ? '未命名剧集' : episode.id)
                          : episode.label,
                      style: followTextStyle(
                        size: ui.fs(13.5),
                        weight: FontWeight.w700,
                        color: p.text,
                        height: 1.3,
                      ),
                    ),
                    ...badges,
                  ],
                ),
                if (progressText != null) ...<Widget>[
                  const SizedBox(height: 3),
                  Text(
                    progressText,
                    style: followTextStyle(
                      size: ui.fs(11.5),
                      weight: FontWeight.w600,
                      color: p.accent,
                      height: 1.3,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          FollowButton(
            key: playKey,
            label: '播放',
            glyph: FollowGlyph.play,
            variant: FollowButtonVariant.secondary,
            dense: true,
            onPressed: canPlay ? onPlay : null,
          ),
        ],
      ),
    );
  }
}

class _EpisodeSelectRow extends StatefulWidget {
  const _EpisodeSelectRow({
    super.key,
    required this.episode,
    required this.selected,
    required this.hasNewEvent,
    required this.onTap,
  });

  final FollowEpisode episode;
  final bool selected;
  final bool hasNewEvent;
  final VoidCallback? onTap;

  @override
  State<_EpisodeSelectRow> createState() => _EpisodeSelectRowState();
}

class _EpisodeSelectRowState extends State<_EpisodeSelectRow> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final ep = widget.episode;
    final glow = p.accent.withValues(alpha: p.isDark ? 0.45 : 0.28);
    final watched = ep.watched == true;
    final partial =
        !watched &&
        ep.durationMs > 0 &&
        ep.positionMs > 0 &&
        ep.positionMs < ep.durationMs;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: '${ep.label}，${widget.selected ? '已选' : '未选'}',
      child: FocusableActionDetector(
        enabled: widget.onTap != null,
        mouseCursor: SystemMouseCursors.click,
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        },
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (value) {
          if (_focused != value) setState(() => _focused = value);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: widget.selected
                  ? p.accentSoft
                  : p.surfaceRaised.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: (widget.selected || _focused) ? p.accent : p.outline,
                width: (widget.selected || _focused) ? 2.0 : 1.2,
              ),
              boxShadow: _focused
                  ? <BoxShadow>[
                      BoxShadow(color: glow, blurRadius: 8, spreadRadius: 1),
                    ]
                  : null,
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: widget.selected ? p.accent : p.inputBackground,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: widget.selected ? p.accent : p.outlineStrong,
                      width: 1.6,
                    ),
                  ),
                  child: widget.selected
                      ? FollowGlyphView(
                          glyph: FollowGlyph.check,
                          color: p.onAccent,
                          size: 15,
                          strokeWidth: 2.2,
                        )
                      : null,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Text(
                            ep.label.trim().isEmpty ? ep.id : ep.label,
                            style: followTextStyle(
                              size: ui.fs(13.5),
                              weight: FontWeight.w700,
                              color: p.text,
                            ),
                          ),
                          FollowBadge(
                            label: watched ? '已看' : '未看',
                            color: watched ? p.textMuted : p.warning,
                          ),
                          if (partial)
                            FollowBadge(
                              label:
                                  '看到 ${followProgressPercent(ep.positionMs, ep.durationMs)}%',
                              color: p.accent,
                            ),
                          if (ep.order == null)
                            FollowBadge(label: '顺序未知', color: p.warning),
                          if (widget.hasNewEvent)
                            FollowBadge(label: '上新', color: p.accent),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "移动到" panel listing status buckets and custom groups.
class FollowMovePanel extends StatelessWidget {
  const FollowMovePanel({
    super.key,
    required this.book,
    required this.workIds,
    required this.summaries,
    required this.workTitles,
    required this.onSelectStatus,
    required this.onSelectGroup,
    required this.onNewGroup,
    required this.onClose,
  });

  final FollowBook book;
  final List<String> workIds;
  final Map<String, FollowWorkSummary> summaries;
  final Map<String, String> workTitles;
  final ValueChanged<FollowStatus> onSelectStatus;
  final ValueChanged<String?> onSelectGroup;
  final VoidCallback onNewGroup;
  final VoidCallback onClose;

  bool _allStatus(FollowStatus status) {
    return workIds.isNotEmpty &&
        workIds.every((id) => summaries[id]?.explicitStatus == status);
  }

  bool _allGroup(String? groupId) {
    if (workIds.isEmpty) return false;
    if (groupId == null) {
      return workIds.every((id) => summaries[id]?.groupId == null);
    }
    return workIds.every((id) => summaries[id]?.groupId == groupId);
  }

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    final singleTitle = workIds.length == 1 ? workTitles[workIds.first] : null;
    final anyGrouped = workIds.any((id) => summaries[id]?.groupId != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '移动到',
                    style: followTextStyle(
                      size: ui.fs(18),
                      weight: FontWeight.w800,
                      color: p.text,
                      height: 1.25,
                      title: true,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    singleTitle ?? '已选 ${workIds.length} 部作品',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: followTextStyle(
                      size: ui.fs(12.5),
                      color: p.textMuted,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            FollowButton(
              key: const ValueKey<String>('follow-move-close'),
              label: '关闭移动面板',
              glyph: FollowGlyph.close,
              iconOnly: true,
              variant: FollowButtonVariant.ghost,
              onPressed: onClose,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '追剧状态',
                  style: followTextStyle(
                    size: ui.fs(12),
                    weight: FontWeight.w700,
                    color: p.textMuted,
                  ),
                ),
                const SizedBox(height: 6),
                for (final status in FollowStatus.values) ...<Widget>[
                  FollowOptionRow(
                    key: ValueKey<String>(
                      'follow-move-status-${status.wireName}',
                    ),
                    label: status.label,
                    selected: _allStatus(status),
                    autofocus: status == FollowStatus.watching,
                    onTap: () => onSelectStatus(status),
                  ),
                  const SizedBox(height: 6),
                ],
                const SizedBox(height: 8),
                Text(
                  '自定义分组',
                  style: followTextStyle(
                    size: ui.fs(12),
                    weight: FontWeight.w700,
                    color: p.textMuted,
                  ),
                ),
                const SizedBox(height: 6),
                for (final group in book.groups) ...<Widget>[
                  FollowOptionRow(
                    key: ValueKey<String>('follow-move-group-${group.id}'),
                    label: group.name,
                    selected: _allGroup(group.id),
                    leadingGlyph: FollowGlyph.folder,
                    onTap: () => onSelectGroup(group.id),
                  ),
                  const SizedBox(height: 6),
                ],
                if (anyGrouped) ...<Widget>[
                  FollowOptionRow(
                    key: const ValueKey<String>('follow-move-group-none'),
                    label: '移出分组',
                    subtitle: '只移出自定义分组，追剧状态不变',
                    leadingGlyph: FollowGlyph.close,
                    onTap: () => onSelectGroup(null),
                  ),
                  const SizedBox(height: 6),
                ],
                FollowOptionRow(
                  key: const ValueKey<String>('follow-move-new-group'),
                  label: '新建分组…',
                  subtitle: '创建后把所选作品移入该分组',
                  leadingGlyph: FollowGlyph.plus,
                  onTap: onNewGroup,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Preferences panel with the two persisted switches.
class FollowPrefsPanel extends StatelessWidget {
  const FollowPrefsPanel({
    super.key,
    required this.book,
    required this.saving,
    required this.onAutoMarkChanged,
    required this.onAutoArchiveChanged,
    required this.onClose,
  });

  final FollowBook book;
  final bool saving;
  final ValueChanged<bool> onAutoMarkChanged;
  final ValueChanged<bool> onAutoArchiveChanged;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '追剧偏好',
                style: followTextStyle(
                  size: ui.fs(18),
                  weight: FontWeight.w800,
                  color: p.text,
                  height: 1.25,
                  title: true,
                ),
              ),
            ),
            FollowButton(
              key: const ValueKey<String>('follow-prefs-close'),
              label: '关闭偏好面板',
              glyph: FollowGlyph.close,
              iconOnly: true,
              variant: FollowButtonVariant.ghost,
              onPressed: onClose,
            ),
          ],
        ),
        const SizedBox(height: 12),
        FollowToggle(
          key: const ValueKey<String>('follow-pref-automark'),
          label: '看完自动标记已看',
          description: '播放器播完一集时自动记为已看；关闭后只由你手动标记。',
          value: book.autoMarkWatched,
          autofocus: true,
          onChanged: saving ? null : onAutoMarkChanged,
        ),
        const SizedBox(height: 10),
        FollowToggle(
          key: const ValueKey<String>('follow-pref-autoarchive'),
          label: '完结后自动归档',
          description:
              '仅当作品有可靠完结标记、正片全部看完且偏好开启时，自动归入「已看完」；'
              '已追平但仍在连载不会归档。',
          value: book.autoArchiveEnded,
          onChanged: saving ? null : onAutoArchiveChanged,
        ),
        const SizedBox(height: 10),
        Text(
          '偏好随当前档案与订阅的追剧数据一起保存，并与播放器共用同一份设置。',
          style: followTextStyle(
            size: ui.fs(11.5),
            color: p.textFaint,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

/// Group create / rename dialog body.
class FollowGroupEditorPanel extends StatelessWidget {
  const FollowGroupEditorPanel({
    super.key,
    required this.renaming,
    required this.controller,
    required this.focusNode,
    required this.error,
    required this.onChanged,
    required this.onSubmit,
    required this.onCancel,
  });

  final bool renaming;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String? error;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmit;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.select ||
            key == LogicalKeyboardKey.gameButtonA) {
          onSubmit();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            renaming ? '重命名分组' : '新建分组',
            style: followTextStyle(
              size: ui.fs(18),
              weight: FontWeight.w800,
              color: p.text,
              height: 1.25,
              title: true,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '分组名称',
            style: followTextStyle(
              size: ui.fs(12),
              weight: FontWeight.w700,
              color: p.textMuted,
            ),
          ),
          const SizedBox(height: 6),
          FollowTextField(
            key: const ValueKey<String>('follow-group-input'),
            controller: controller,
            focusNode: focusNode,
            hint: '例如：周末追',
            autofocus: true,
            semanticLabel: '分组名称',
            onChanged: onChanged,
            onSubmitted: (_) => onSubmit(),
          ),
          if (error != null) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: FollowGlyphView(
                    glyph: FollowGlyph.alert,
                    color: p.danger,
                    size: 13,
                  ),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    error!,
                    key: const ValueKey<String>('follow-group-error'),
                    style: followTextStyle(
                      size: ui.fs(12),
                      weight: FontWeight.w600,
                      color: p.danger,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          Text(
            '最多 $kFollowGroupNameMaxLength 个字；名称不能为空或与已有分组重复。',
            style: followTextStyle(
              size: ui.fs(11.5),
              color: p.textFaint,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 14),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              FollowButton(
                key: const ValueKey<String>('follow-group-cancel'),
                label: '取消',
                variant: FollowButtonVariant.ghost,
                onPressed: onCancel,
              ),
              FollowButton(
                key: const ValueKey<String>('follow-group-confirm'),
                label: '保存',
                glyph: FollowGlyph.check,
                variant: FollowButtonVariant.primary,
                onPressed: onSubmit,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Delete-group confirmation dialog body.
class FollowDeleteGroupPanel extends StatelessWidget {
  const FollowDeleteGroupPanel({
    super.key,
    required this.groupName,
    required this.onConfirm,
    required this.onCancel,
  });

  final String groupName;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: p.dangerSoft,
                borderRadius: BorderRadius.circular(10),
              ),
              alignment: Alignment.center,
              child: FollowGlyphView(
                glyph: FollowGlyph.trash,
                color: p.danger,
                size: 18,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '删除分组',
                style: followTextStyle(
                  size: ui.fs(18),
                  weight: FontWeight.w800,
                  color: p.text,
                  height: 1.25,
                  title: true,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          '确定删除分组「$groupName」吗？',
          style: followTextStyle(
            size: ui.fs(13.5),
            weight: FontWeight.w600,
            color: p.text,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '组内作品不会被删除，收藏、历史与观看进度都会保留，作品会回到默认分类。',
          style: followTextStyle(
            size: ui.fs(12),
            color: p.textMuted,
            height: 1.5,
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FollowButton(
              key: const ValueKey<String>('follow-delete-cancel'),
              label: '取消',
              variant: FollowButtonVariant.secondary,
              autofocus: true,
              onPressed: onCancel,
            ),
            FollowButton(
              key: const ValueKey<String>('follow-delete-confirm'),
              label: '删除',
              glyph: FollowGlyph.trash,
              variant: FollowButtonVariant.danger,
              onPressed: onConfirm,
            ),
          ],
        ),
      ],
    );
  }
}

class _PanelSectionTitle extends StatelessWidget {
  const _PanelSectionTitle({required this.label, this.warning = false});

  final String label;
  final bool warning;

  @override
  Widget build(BuildContext context) {
    final ui = FollowUi.of(context);
    final p = ui.palette;
    return Text(
      label,
      style: followTextStyle(
        size: ui.fs(12),
        weight: FontWeight.w700,
        color: warning ? p.warning : p.textMuted,
        height: 1.3,
      ),
    );
  }
}
