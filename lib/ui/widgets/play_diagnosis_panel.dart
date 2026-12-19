import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../models/site_config.dart';
import '../../services/diagnostics/play_diagnosis.dart';
import '../../services/matching/source_ranking.dart';
import '../pages/player/player_sheet.dart';

/// 播放器「本次播放诊断」浮层（点播 / 直播共用）。
Future<void> showPlayDiagnosisSheet(
  BuildContext context, {
  PlayDiagnosisRecorder? recorder,
  String memberKey = 'default',
}) {
  final target = recorder ?? PlayDiagnosisRecorder.instance;
  return showPlayerSheet<void>(
    context,
    title: '本次播放诊断',
    builder: (ctx) => PlayDiagnosisBody(recorder: target, memberKey: memberKey),
  );
}

/// 诊断内容：首屏先回答「卡在哪一步 / 耗时 / 能做什么」。
class PlayDiagnosisBody extends StatefulWidget {
  const PlayDiagnosisBody({
    super.key,
    required this.recorder,
    this.memberKey = 'default',
  });

  final PlayDiagnosisRecorder recorder;
  final String memberKey;

  @override
  State<PlayDiagnosisBody> createState() => _PlayDiagnosisBodyState();
}

class _PlayDiagnosisBodyState extends State<PlayDiagnosisBody> {
  bool _expanded = false;
  bool _previewVisible = false;
  String? _copyHint;

  Future<void> _copy(PlayDiagnosisReport report) async {
    if (report.ephemeral) {
      setState(() => _copyHint = '无痕会话不生成可复制报告');
      return;
    }
    final text = widget.recorder.buildPreview(report);
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copyHint = '已复制脱敏报告');
  }

  void _clear() {
    widget.recorder.clear(memberKey: widget.memberKey);
    setState(() {
      _expanded = false;
      _previewVisible = false;
      _copyHint = '已清空本次诊断';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final report = widget.recorder.reportForMember(widget.memberKey);
    if (report == null) {
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '暂无播放记录（无样本）。开始播放后再打开这里即可查看卡在哪一步。',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            RecentLineStatsBody(
              recorder: widget.recorder,
              memberKey: widget.memberKey,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  autofocus: true,
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('关闭'),
                ),
                OutlinedButton(onPressed: _clear, child: const Text('清空')),
              ],
            ),
          ],
        ),
      );
    }
    if (report.ephemeral) {
      return SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('无痕 / 临时会话只提供即时提示：不记录本次播放诊断，不进入近期统计，也不生成可复制报告。'),
            const SizedBox(height: 8),
            RecentLineStatsBody(
              recorder: widget.recorder,
              memberKey: widget.memberKey,
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  autofocus: true,
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('关闭'),
                ),
                OutlinedButton(
                  onPressed: () => setState(() => _copyHint = '无痕会话不生成可复制报告'),
                  child: const Text('复制脱敏报告'),
                ),
              ],
            ),
            if (_copyHint != null) ...[
              const SizedBox(height: 8),
              Text(_copyHint!, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      );
    }
    final summary = _summaryLine(report);
    final preview = widget.recorder.buildPreview(report);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 首屏回答三件事：卡在哪一步、耗时、能做什么。
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.5,
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  summary.headline,
                  key: const Key('play-diagnosis-headline'),
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  '结果：${PlayDiagnosisText.outcome(report.outcome)}'
                  '${report.failure == DiagnoseFailure.none ? '' : '（${PlayDiagnosisText.failure(report.failure)}）'}',
                ),
                Text(
                  '当前内核：${report.kernel.name}'
                  ' · ${report.kind.name} · ${report.startKind.name}',
                ),
                if (report.suggestions.isNotEmpty)
                  Text(
                    '可做：${report.suggestions.map(PlayDiagnosisText.advice).join('；')}',
                    key: const Key('play-diagnosis-advice'),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Text('分段耗时', style: theme.textTheme.labelLarge),
          const SizedBox(height: 4),
          for (final entry in report.stages.entries)
            Text(
              '${PlayDiagnosisText.stage(PlayStage.values.firstWhere((s) => s.name == entry.key))}：'
              '${PlayDiagnosisText.timing(entry.value)}',
            ),
          Text(
            report.outcome == RequestOutcome.success && !report.playbackObserved
                ? '播放中缓冲：观测中（仍在播放，未能观测完整）'
                : (report.bufferingCount == 0 && report.bufferingTotalMs == 0
                      ? '播放中缓冲：未发生'
                      : '播放中缓冲：${report.bufferingCount} 次，共 ${report.bufferingTotalMs} ms'),
            key: const Key('play-diagnosis-buffering'),
          ),
          const SizedBox(height: 4),
          Text(switch (report.firstFrameAvailability) {
            FirstFrameAvailability.observed => '首帧：已观测到真实首帧',
            FirstFrameAvailability.noRealEvent => '首帧：未观测到真实首帧（仅初始化完成）',
            FirstFrameAvailability.unknown => '首帧：未知（无法测量）',
          }, key: const Key('play-diagnosis-first-frame')),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton(
                autofocus: true,
                key: const Key('play-diagnosis-expand'),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? '收起详情' : '展开详情'),
              ),
              OutlinedButton(
                key: const Key('play-diagnosis-preview'),
                onPressed: () =>
                    setState(() => _previewVisible = !_previewVisible),
                child: Text(_previewVisible ? '收起脱敏预览' : '脱敏预览'),
              ),
              OutlinedButton(
                key: const Key('play-diagnosis-copy'),
                onPressed: () => _copy(report),
                child: const Text('复制脱敏报告'),
              ),
              OutlinedButton(
                key: const Key('play-diagnosis-clear'),
                onPressed: _clear,
                child: const Text('清空'),
              ),
            ],
          ),
          if (_copyHint != null) ...[
            const SizedBox(height: 6),
            Text(_copyHint!, style: theme.textTheme.bodySmall),
          ],
          if (_previewVisible) ...[
            const SizedBox(height: 8),
            Text('脱敏预览（仅固定字段与匿名标识）', style: theme.textTheme.labelLarge),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                preview,
                key: const Key('play-diagnosis-preview-text'),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ),
          ],
          if (_expanded) ...[
            const SizedBox(height: 10),
            Text(
              '线路尝试（${report.attempts.length} 次）',
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            if (report.attempts.isEmpty)
              const Text('尚无线路尝试（无样本）')
            else
              for (final attempt in report.attempts)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '尝试 ${attempt.index + 1}'
                        '${attempt.isSwitched ? ' · 换线' : ''}'
                        '${attempt.isRetry ? ' · 重试' : ''}'
                        ' · ${attempt.outcome.name}'
                        '${attempt.failure == DiagnoseFailure.none ? '' : '（${PlayDiagnosisText.failure(attempt.failure)}）'}',
                        style: theme.textTheme.labelMedium,
                      ),
                      if (attempt.safeLineRef != null)
                        Text('线路匿名引用：${attempt.safeLineRef}'),
                      Text('吞吐：${PlayDiagnosisText.throughput(attempt)}'),
                      Text('码率：${PlayDiagnosisText.mediaBitrate(attempt)}'),
                      Text(
                        attempt.outcome == AttemptOutcome.success &&
                                !attempt.bufferingObserved
                            ? '播放中缓冲：观测中（未能观测完整）'
                            : (attempt.bufferingCount == 0
                                  ? '播放中缓冲：未发生'
                                  : '播放中缓冲：${attempt.bufferingCount} 次 / ${attempt.bufferingTotalMs} ms'),
                      ),
                    ],
                  ),
                ),
          ],
        ],
      ),
    );
  }

  ({String headline}) _summaryLine(PlayDiagnosisReport report) {
    final elapsed = report.elapsedMs == null
        ? '耗时未知'
        : '耗时 ${report.elapsedMs} ms';
    switch (report.outcome) {
      case RequestOutcome.success:
        if (report.playbackInterruption != DiagnoseFailure.none) {
          return (
            headline:
                '起播成功，之后播放中断：${PlayDiagnosisText.failure(report.playbackInterruption)}（起播耗时 ${report.elapsedMs ?? 0} ms）',
          );
        }
        if (report.playing) {
          return (
            headline: '未卡住：本次播放已起播，仍在播放（起播耗时 ${report.elapsedMs ?? 0} ms）',
          );
        }
        return (headline: '未卡住：本次播放成功起播（$elapsed）');
      case RequestOutcome.cancelled:
        return (headline: '已取消：用户取消了本次播放请求（$elapsed）');
      case RequestOutcome.failed:
        final stage = report.stuckStage;
        final where = stage == null ? '未知环节' : PlayDiagnosisText.stage(stage);
        return (
          headline:
              '卡在$where：${PlayDiagnosisText.failure(report.failure)}（$elapsed）',
        );
      case RequestOutcome.inProgress:
        final stage = report.stuckStage;
        final where = stage == null ? '准备中' : PlayDiagnosisText.stage(stage);
        return (headline: '正在$where（已等待 ${report.elapsedMs ?? 0} ms）');
    }
  }
}

/// 普通设置 / 沉浸设置共用的「近期线路质量」弹窗（当前窗口本次运行范围）。
Future<void> showRecentLineStatsDialog(
  BuildContext context, {
  PlayDiagnosisRecorder? recorder,
  String memberKey = 'default',
}) {
  final target = recorder ?? PlayDiagnosisRecorder.instance;
  return showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: RecentLineStatsBody(
            recorder: target,
            memberKey: memberKey,
            onClose: () => Navigator.of(ctx).pop(),
          ),
        ),
      ),
    ),
  );
}

class RecentLineStatsBody extends StatefulWidget {
  const RecentLineStatsBody({
    super.key,
    required this.recorder,
    this.memberKey = 'default',
    this.onClose,
  });

  final PlayDiagnosisRecorder recorder;
  final String memberKey;
  final VoidCallback? onClose;

  @override
  State<RecentLineStatsBody> createState() => _RecentLineStatsBodyState();
}

class _RecentLineStatsBodyState extends State<RecentLineStatsBody> {
  SourceQualityPrefs _prefs = const SourceQualityPrefs();

  @override
  void initState() {
    super.initState();
    SourceQualityStore.load(memberKey: widget.memberKey).then((value) {
      if (mounted) setState(() => _prefs = value);
    });
  }

  Future<void> _updatePrefs(SourceQualityPrefs next) async {
    await SourceQualityStore.save(next, memberKey: widget.memberKey);
    if (mounted) setState(() => _prefs = next);
  }

  /// 偏好与屏蔽管理：独立于统计样本是否为空，重启/关闭统计/清空统计后仍可查看与解除。
  Widget _prefsAndBlocks(BuildContext context, ThemeData theme) {
    final app = context
        .dependOnInheritedWidgetOfExactType<AppScope>()
        ?.notifier;
    final profile = app?.activeProfileId ?? '';
    final stats = widget.recorder.recentStats(memberKey: widget.memberKey);
    final lineKeys = <String>{
      ...stats.byLine.keys,
      ..._prefs.blockedLines,
    }.toList()..sort();
    final usable = app?.usableSites ?? const <SourceBean>[];
    final legacyBlocked = _prefs.blockedSources.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 6),
        Text(
          '画质偏好（默认仅软排序；显式开启硬筛选后才跳过低于偏好线路）',
          style: theme.textTheme.labelMedium,
        ),
        Wrap(
          spacing: 8,
          children: [
            for (final pref in QualityPreference.values)
              TextButton(
                key: ValueKey('quality-pref-${pref.name}'),
                onPressed: () => unawaited(
                  _updatePrefs(_prefs.copyWith(preferQuality: pref)),
                ),
                child: Text(
                  '${_prefs.preferQuality == pref ? '✓ ' : ''}${switch (pref) {
                    QualityPreference.auto => '自动',
                    QualityPreference.high1080 => '优先 1080P+',
                    QualityPreference.uhd4k => '优先 4K',
                  }}',
                ),
              ),
          ],
        ),
        Row(
          children: [
            const Expanded(
              child: Text(
                '仅接受达到画质偏好的自动候选（硬筛选）',
                style: TextStyle(fontSize: 12),
              ),
            ),
            Switch(
              key: const Key('quality-strict-toggle'),
              value: _prefs.strictQualityFilter,
              onChanged: (v) => unawaited(
                _updatePrefs(_prefs.copyWith(strictQualityFilter: v)),
              ),
            ),
          ],
        ),
        if (lineKeys.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text('已屏蔽 / 样本线路（可解除屏蔽）', style: theme.textTheme.labelMedium),
          for (final lineKey in lineKeys) ...[
            Text(
              '${stats.byLine[lineKey]?.lineKey == lineKey ? lineKey : lineKey}'
              '${_prefs.blockedLines.contains(lineKey) ? '（已屏蔽）' : ''}',
              style: const TextStyle(fontSize: 12),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                key: ValueKey('quality-block-line-$lineKey'),
                onPressed: () {
                  final next = Set<String>.from(_prefs.blockedLines);
                  if (!next.remove(lineKey)) next.add(lineKey);
                  unawaited(_updatePrefs(_prefs.copyWith(blockedLines: next)));
                },
                child: Text(
                  _prefs.blockedLines.contains(lineKey) ? '取消屏蔽该线路' : '屏蔽该线路',
                ),
              ),
            ),
          ],
        ],
        const SizedBox(height: 4),
        Text(
          '来源屏蔽（按成员与当前订阅隔离；屏蔽后不参与搜索与自动选源）',
          style: theme.textTheme.labelMedium,
        ),
        if (usable.isNotEmpty) ...[
          for (final site in usable)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${site.displayName}'
                      '${_prefs.isSourceBlocked(profile, site.key) ? '（已屏蔽）' : ''}'
                      ' · ${stats.bySource[SourceQualityScorer.sourceKeyFor(profile, site.key)]?.success ?? 0} 成功 / '
                      '${stats.bySource[SourceQualityScorer.sourceKeyFor(profile, site.key)]?.failed ?? 0} 失败',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  OutlinedButton(
                    key: ValueKey('quality-block-source-${site.key}'),
                    onPressed: () {
                      final scoped = SourceQualityScorer.sourceKeyFor(
                        profile,
                        site.key,
                      );
                      final nextKeys = Set<String>.from(
                        _prefs.blockedSourceKeys,
                      );
                      final blocked = _prefs.isSourceBlocked(profile, site.key);
                      if (blocked) {
                        nextKeys.remove(scoped);
                      } else {
                        nextKeys.add(scoped);
                      }
                      final nextLegacy = Set<String>.from(_prefs.blockedSources)
                        ..remove(site.key);
                      unawaited(
                        _updatePrefs(
                          _prefs.copyWith(
                            blockedSourceKeys: nextKeys,
                            blockedSources: nextLegacy,
                          ),
                        ),
                      );
                    },
                    child: Text(
                      _prefs.isSourceBlocked(profile, site.key)
                          ? '取消屏蔽该来源'
                          : '屏蔽该来源',
                    ),
                  ),
                ],
              ),
            ),
        ] else
          const Text('当前没有可用来源；历史屏蔽键仍可在下方解除。', style: TextStyle(fontSize: 12)),
        for (final key in legacyBlocked)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: ValueKey('quality-unblock-legacy-$key'),
              onPressed: () {
                final next = Set<String>.from(_prefs.blockedSources)
                  ..remove(key);
                unawaited(_updatePrefs(_prefs.copyWith(blockedSources: next)));
              },
              child: Text('取消旧版屏蔽来源：$key'),
            ),
          ),
      ],
    );
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _clear() {
    widget.recorder.clearRecent(memberKey: widget.memberKey);
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final stats = widget.recorder.recentStats(memberKey: widget.memberKey);
    final rate = stats.successRate;
    String groupLine(String title, Map<String, RecentGroupStats> map) {
      if (map.isEmpty) return '$title：无样本';
      final parts = map.entries
          .map(
            (e) =>
                '${e.key} 成功${e.value.success}/失败${e.value.failed}/取消${e.value.cancelled}',
          )
          .join('，');
      return '$title：$parts';
    }

    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('近期线路质量', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            '范围：${stats.scopeLabel}（不含其它窗口或其它设备）',
            key: const Key('recent-stats-scope'),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          if (stats.sampleCount == 0)
            const Text('当前窗口暂无近期线路样本（无样本）。', key: Key('recent-stats-empty'))
          else ...[
            Text(
              '样本量：${stats.sampleCount} / 上限 ${stats.capacity}（按成员隔离，最近优先保留）',
              key: const Key('recent-stats-samples'),
            ),
            Text(
              rate == null
                  ? '成功率：无有效样本（取消不计入分母）'
                  : '成功率：${(rate * 100).toStringAsFixed(1)}% '
                        '（成功 ${stats.successCount} / 失败 ${stats.failureCount} / 取消 ${stats.cancelledCount}）',
              key: const Key('recent-stats-rate'),
            ),
            Text(
              '请求样本：${stats.requestSampleCount}（成功 ${stats.requestSuccessCount} / 失败 ${stats.requestFailureCount} / 取消 ${stats.requestCancelledCount}）'
              ' · 播放中断 ${stats.playbackInterruptedCount} 次'
              ' · 播放观测完成 ${stats.observedPlaybackSamples} / 未完成 ${stats.unobservedPlaybackSamples}',
              key: const Key('recent-stats-requests'),
            ),
            Text(
              '平均取链：${stats.avgLinkMs == null ? '无法测量' : '${stats.avgLinkMs} ms'}'
              ' · 平均初始化：${stats.avgInitMs == null ? '无法测量' : '${stats.avgInitMs} ms'}'
              ' · 平均起播：${stats.avgStartupMs == null ? '无法测量' : '${stats.avgStartupMs} ms'}',
            ),
            Text(
              stats.observedPlaybackSamples == 0 &&
                      stats.unobservedPlaybackSamples > 0
                  ? '播放中缓冲：观测未完成（仍在播放或未退出）'
                  : (stats.bufferingEvents == 0
                        ? '播放中缓冲：未发生（已观测完成的播放）'
                        : '播放中缓冲：${stats.bufferingEvents} 次 / ${stats.bufferingTotalMs} ms'),
            ),
            if (stats.byLine.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('按稳定线路（匿名引用；可屏蔽线路）：', style: theme.textTheme.labelMedium),
              for (final line in stats.byLine.values) ...[
                Text(
                  '${line.lineKey}：评分 ${SourceQualityScorer.scoreFromLine(line).toStringAsFixed(0)}，'
                  '样本 ${line.samples}，'
                  '成功率 ${line.successRate == null ? '无有效样本' : '${(line.successRate! * 100).toStringAsFixed(1)}%'}'
                  '（成功 ${line.success} / 失败 ${line.failed} / 取消 ${line.cancelled}）'
                  '，平均起播 ${line.avgStartupMs == null ? '无法测量' : '${line.avgStartupMs} ms'}'
                  '，缓冲 ${line.bufferingEvents} 次，近期失败 ${line.recentFailureCount}'
                  '${line.lastFailure == null ? '' : '（${PlayDiagnosisText.failure(line.lastFailure!)}）'}',
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    key: ValueKey('quality-block-line-${line.lineKey}'),
                    onPressed: () {
                      final next = Set<String>.from(_prefs.blockedLines);
                      if (!next.remove(line.lineKey)) next.add(line.lineKey);
                      unawaited(
                        _updatePrefs(_prefs.copyWith(blockedLines: next)),
                      );
                    },
                    child: Text(
                      _prefs.blockedLines.contains(line.lineKey)
                          ? '取消屏蔽该线路'
                          : '屏蔽该线路',
                    ),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 8),
            Text(groupLine('按点播/直播', stats.byKind)),
            Text(groupLine('按平台', stats.byPlatform)),
            Text(groupLine('按实际内核', stats.byKernel)),
            Text(groupLine('按冷/热启动', stats.byStartKind)),
            Text(groupLine('按来源', stats.bySource)),
          ],
          _prefsAndBlocks(context, theme),
          const SizedBox(height: 8),
          Row(
            children: [
              const Expanded(child: Text('记录线路质量统计（禁用后不归档样本，不污染排序）')),
              Switch(
                key: const Key('recent-stats-enabled'),
                value: widget.recorder.statisticsEnabled,
                onChanged: (value) {
                  widget.recorder.setStatisticsEnabled(value);
                  _refresh();
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                autofocus: true,
                key: const Key('recent-stats-close'),
                onPressed:
                    widget.onClose ?? () => Navigator.of(context).maybePop(),
                child: const Text('关闭'),
              ),
              OutlinedButton(
                key: const Key('recent-stats-clear'),
                onPressed:
                    stats.sampleCount == 0 && stats.requestSampleCount == 0
                    ? null
                    : _clear,
                child: const Text('清空近期统计'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
