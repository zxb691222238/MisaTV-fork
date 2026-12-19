import 'package:material_ui/material_ui.dart';

import '../../../services/subtitle/embedded_subtitle.dart';
import 'player_sheet.dart';

Future<Map<String, String>?> showPlayerSubtitleMenu(
  BuildContext context, {
  required List<EmbeddedSubtitle> tracks,
  required String mode,
  required int? activeIndex,
  required String status,
  int offsetMs = 0,
  bool offsetEnabled = true,
  ValueChanged<int>? onOffsetPreview,
}) {
  return showPlayerSheet<Map<String, String>>(
    context,
    title: '字幕',
    builder: (ctx) {
      Widget action(String key, String label, IconData icon, {String? hint}) {
        final selected = mode == key;
        return PlayerSheetTile(
          title: label,
          leading: Icon(selected ? Icons.check_circle_rounded : icon),
          subtitle: selected && status.isNotEmpty ? status : hint,
          onTap: () => Navigator.of(ctx).pop({'mode': key}),
        );
      }

      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                action('off', '关闭字幕', Icons.subtitles_off_outlined),
                action(
                  'auto',
                  '自动选择',
                  Icons.auto_awesome_outlined,
                  hint: '优先简体中文、繁体中文',
                ),
                const Divider(),
                Text('内嵌字幕', style: Theme.of(ctx).textTheme.titleSmall),
                if (tracks.isEmpty) const Text('未检测到内嵌字幕'),
                for (final track in tracks)
                  PlayerSheetTile(
                    leading: Icon(
                      activeIndex == track.index
                          ? Icons.check_circle_rounded
                          : Icons.subtitles_outlined,
                      color: activeIndex == track.index
                          ? Theme.of(ctx).colorScheme.primary
                          : null,
                    ),
                    title: track.displayName(tracks),
                    subtitle: [
                      '轨道 ${track.index + 1}',
                      if (track.language.isNotEmpty &&
                          track.label != track.language)
                        track.language,
                      if (track.codec.isNotEmpty) track.codec.toUpperCase(),
                      if (track.isDefault) '默认',
                    ].join(' · '),
                    onTap: () => Navigator.of(ctx).pop(track.choice(tracks)),
                  ),
                const Divider(),
                Text('外挂字幕', style: Theme.of(ctx).textTheme.titleSmall),
                action('local', '加载本地字幕', Icons.folder_open_rounded),
                action('online', '在线搜索字幕', Icons.search_rounded),
                const Divider(),
                Text('字幕延迟（毫秒）', style: Theme.of(ctx).textTheme.titleSmall),
                _SubtitleOffsetEditor(
                  initialMs: offsetMs,
                  enabled: offsetEnabled,
                  onPreview: (ms) {
                    onOffsetPreview?.call(ms);
                    setSheetState(() {});
                  },
                  onCommit: (ms) =>
                      Navigator.of(ctx).pop({'mode': 'offset', 'ms': '$ms'}),
                  onCancel: () => Navigator.of(ctx).pop(),
                ),
              ],
            ),
          );
        },
      );
    },
  );
}

class _SubtitleOffsetEditor extends StatefulWidget {
  const _SubtitleOffsetEditor({
    required this.initialMs,
    required this.enabled,
    required this.onPreview,
    required this.onCommit,
    required this.onCancel,
  });

  final int initialMs;
  final bool enabled;
  final ValueChanged<int> onPreview;
  final ValueChanged<int> onCommit;
  final VoidCallback onCancel;

  @override
  State<_SubtitleOffsetEditor> createState() => _SubtitleOffsetEditorState();
}

class _SubtitleOffsetEditorState extends State<_SubtitleOffsetEditor> {
  late int _draft = widget.initialMs;
  String _error = '';
  final TextEditingController _textController = TextEditingController();

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _apply(int next) {
    if (!widget.enabled) return;
    final clamped = next.clamp(-60000, 60000);
    setState(() {
      _draft = clamped;
      _error = '';
    });
    widget.onPreview(clamped);
  }

  void _applyExact() {
    final raw = _textController.text.trim().replaceAll('ms', '').trim();
    final value = int.tryParse(raw);
    if (value == null) {
      setState(() => _error = '请输入整数毫秒，例如 500 或 -250');
      return;
    }
    _apply(value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    final signed = _draft > 0 ? '+$_draft' : '$_draft';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          enabled ? '当前偏移：$signed ms（正值=字幕推迟）' : '当前未加载外挂字幕：内嵌/未加载字幕暂不支持偏移',
          key: const ValueKey('subtitle-offset-value'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            OutlinedButton(
              key: const ValueKey('subtitle-offset-minus-500'),
              onPressed: enabled ? () => _apply(_draft - 500) : null,
              child: const Text('-500'),
            ),
            OutlinedButton(
              key: const ValueKey('subtitle-offset-minus-100'),
              onPressed: enabled ? () => _apply(_draft - 100) : null,
              child: const Text('-100'),
            ),
            OutlinedButton(
              key: const ValueKey('subtitle-offset-plus-100'),
              onPressed: enabled ? () => _apply(_draft + 100) : null,
              child: const Text('+100'),
            ),
            OutlinedButton(
              key: const ValueKey('subtitle-offset-plus-500'),
              onPressed: enabled ? () => _apply(_draft + 500) : null,
              child: const Text('+500'),
            ),
            OutlinedButton(
              key: const ValueKey('subtitle-offset-zero'),
              onPressed: enabled ? () => _apply(0) : null,
              child: const Text('归零'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('subtitle-offset-input'),
                controller: _textController,
                enabled: enabled,
                keyboardType: const TextInputType.numberWithOptions(
                  signed: true,
                ),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '精确毫秒，如 500 或 -250',
                ),
                onSubmitted: (_) => _applyExact(),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('subtitle-offset-apply-input'),
              onPressed: enabled ? _applyExact : null,
              child: const Text('应用'),
            ),
          ],
        ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _error,
              key: const ValueKey('subtitle-offset-error'),
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 12,
              ),
            ),
          ),
        const SizedBox(height: 6),
        const Text(
          '偏移按成员 + 作品/集/可信版本记忆；仅作用于外挂字幕副本，不改写源字幕；无痕不保存。',
          key: ValueKey('subtitle-offset-scope'),
          style: TextStyle(fontSize: 12),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            TextButton(
              key: const ValueKey('subtitle-offset-cancel'),
              onPressed: widget.onCancel,
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: const ValueKey('subtitle-offset-confirm'),
              onPressed: enabled ? () => widget.onCommit(_draft) : null,
              child: const Text('确定'),
            ),
          ],
        ),
      ],
    );
  }
}
