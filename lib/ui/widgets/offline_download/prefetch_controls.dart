import 'package:material_ui/material_ui.dart';

import '../../../services/download/download_settings.dart';

/// 连播预取控件（由 A 嵌入设置页；B 负责交互与范围说明）。
class PrefetchControls extends StatelessWidget {
  const PrefetchControls({
    super.key,
    required this.settings,
    required this.onChanged,
  });

  final PrefetchSettings settings;
  final ValueChanged<PrefetchSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final mode in PrefetchMode.values)
              ChoiceChip(
                key: ValueKey('prefetch-mode-${mode.wire}'),
                label: Text(mode.label),
                selected: settings.mode == mode,
                onSelected: (_) => onChanged(settings.copyWith(mode: mode)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '仅支持 Windows 单码率 HLS 点播；只预取可信下一集的首个分片进入边播缓存，'
          '不代表整集可离线观看。不会为预取触发登录、付费、网页嗅探或外部应用。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
            height: 1.4,
          ),
        ),
        SwitchListTile(
          key: const ValueKey('prefetch-wifi-only'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('仅 Wi-Fi 预取'),
          subtitle: const Text('网络类型未知或移动网络时不启动'),
          value: settings.wifiOnly,
          onChanged: settings.enabled
              ? (value) => onChanged(settings.copyWith(wifiOnly: value))
              : null,
        ),
        _LimitRow(
          sliderKey: const ValueKey('prefetch-space-limit'),
          title: '空间上限',
          valueLabel: settings.spaceLimitMb == 0
              ? '不限制'
              : '${settings.spaceLimitMb} MB',
          value: settings.spaceLimitMb.clamp(64, 4096).toDouble(),
          min: 64,
          max: 4096,
          divisions: 63,
          enabled: settings.enabled,
          onChanged: (value) =>
              onChanged(settings.copyWith(spaceLimitMb: value.round())),
        ),
        _LimitRow(
          sliderKey: const ValueKey('prefetch-traffic-limit'),
          title: '流量上限',
          valueLabel: settings.trafficLimitMb == 0
              ? '不限制'
              : '${settings.trafficLimitMb} MB',
          value: settings.trafficLimitMb.clamp(16, 2048).toDouble(),
          min: 16,
          max: 2048,
          divisions: 127,
          enabled: settings.enabled,
          onChanged: (value) =>
              onChanged(settings.copyWith(trafficLimitMb: value.round())),
        ),
      ],
    );
  }
}

/// 缓存保留与自动清理策略控件（自动看完清理默认关闭）。
class DownloadPolicyControls extends StatelessWidget {
  const DownloadPolicyControls({
    super.key,
    required this.settings,
    required this.onChanged,
  });

  final DownloadSettings settings;
  final ValueChanged<DownloadSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          key: const ValueKey('download-auto-clean-watched'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('看完自动清理托管缓存'),
          subtitle: const Text('默认关闭；开启后仅清理符合条件、未被保留/共享/占用的托管可清理内容'),
          value: settings.autoCleanWatched,
          onChanged: (value) =>
              onChanged(settings.copyWith(autoCleanWatched: value)),
        ),
        _LimitRow(
          sliderKey: const ValueKey('download-cache-quota'),
          title: '流式缓存配额',
          valueLabel: '${settings.cacheQuotaMb} MB',
          value: settings.cacheQuotaMb.clamp(64, 8192).toDouble(),
          min: 64,
          max: 8192,
          divisions: 127,
          enabled: true,
          onChanged: (value) =>
              onChanged(settings.copyWith(cacheQuotaMb: value.round())),
        ),
        Text(
          '保留项、外部原片、未完成任务和共享引用不受自动清理影响。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
          ),
        ),
      ],
    );
  }
}

class _LimitRow extends StatelessWidget {
  const _LimitRow({
    required this.sliderKey,
    required this.title,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.enabled,
    required this.onChanged,
  });

  final Key sliderKey;
  final String title;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final bool enabled;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(title, style: theme.textTheme.bodySmall),
            const Spacer(),
            Text(valueLabel, style: theme.textTheme.labelSmall),
          ],
        ),
        Slider(
          key: sliderKey,
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: enabled ? onChanged : null,
        ),
      ],
    );
  }
}
