import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../services/content_filter.dart';
import '../../state/app_state.dart';

/// 内容过滤（R18 屏蔽）的完整交互：开关 + 关闭密码 + 屏蔽关键词。
///
/// 原本长在设置页「安全与关于」分页里的一个 `_Section`，与设置页的大量私有
/// part 混在一起。抽成独立模块后「功能」页可以直接引用，设置页那边整块移除，
/// 两处不会各留一份实现。
///
/// 依赖 AppState 的三件事：读 `contentFilter`、写 `setContentFilter`、
/// 以及关闭过滤时必须校验的密码摘要（密码规则在 services/content_filter.dart）。
class ContentFilterSection extends StatelessWidget {
  const ContentFilterSection({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filter = app.contentFilter;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          value: filter.enabled,
          onChanged: (v) => toggleContentFilter(context, app, v),
          title: const Text('屏蔽 R18 / 成人内容'),
          subtitle: const Text(
            '开启时设置关闭密码，关闭过滤必须输入该密码，防止儿童误关；'
            '命中关键词的条目与分类会从首页、分类与搜索结果里隐藏',
          ),
          contentPadding: EdgeInsets.zero,
        ),
        const Divider(height: 20),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            Icons.rule_rounded,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
          ),
          title: const Text('屏蔽关键词'),
          subtitle: Text(
            filter.keywords.isEmpty
                ? '未设置关键词（当前不会过滤任何内容）'
                : '${filter.keywords.join(' · ')}'
                      '${filter.enabled ? '' : '（过滤已关闭，暂不生效）'}',
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => editContentFilterKeywords(context),
        ),
        const Divider(height: 20),
        Text(
          '关键词不区分大小写，会匹配片名、备注、类型、地区、标签与来源名称；'
          '分类名（如「伦理片」）命中时会从分类栏隐藏，其内容也不会出现在搜索结果里。'
          '过滤只影响浏览与搜索，收藏和历史记录不会被删除；'
          '关闭过滤需要输入开启时设置的密码。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

/// 内容过滤折叠摘要：开关状态与屏蔽词数量。
///
/// 与设置页其他区块的摘要样式一致，供功能页的折叠标题使用。
class ContentFilterSummary extends StatelessWidget {
  const ContentFilterSummary({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
    );
    final filter = app.contentFilter;
    final lock = filter.hasPassword ? ' · 已设置关闭密码' : '';
    return Row(
      children: [
        Text(
          '${filter.enabled ? 'R18 过滤已开启' : 'R18 过滤已关闭'}$lock',
          style: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            '${filter.keywords.length} 个屏蔽词 · 点击展开管理',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: hint,
          ),
        ),
      ],
    );
  }
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}

/// 开启 / 关闭 R18 过滤：开启时设置关闭密码，关闭时必须验证该密码。
Future<void> toggleContentFilter(
  BuildContext context,
  AppState app,
  bool enable,
) async {
  if (enable) {
    if (app.contentFilter.hasPassword) {
      await app.setContentFilter(app.contentFilter.copyWith(enabled: true));
      return;
    }
    final password = await showDialog<String>(
      context: context,
      builder: (_) => const _SetFilterPasswordDialog(),
    );
    if (password == null) return;
    await app.setContentFilter(
      app.contentFilter.copyWith(
        enabled: true,
        passwordHash: hashContentFilterPassword(password),
      ),
    );
    return;
  }

  // 旧配置可能已开启但没有密码：允许直接关闭，下次开启时会补设密码。
  if (!app.contentFilter.hasPassword) {
    await app.setContentFilter(app.contentFilter.copyWith(enabled: false));
    return;
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => _VerifyFilterPasswordDialog(settings: app.contentFilter),
  );
  if (confirmed != true) return;
  await app.setContentFilter(app.contentFilter.copyWith(enabled: false));
}

/// 家长验证：复用现有内容过滤关闭密码；未设置密码时直接失败。
///
/// 返回 true 仅表示本次验证通过，不保存验证结果，也不代表已经完成任何写入。
Future<bool> verifyGuardianPassword(
  BuildContext context,
  AppState app, {
  String title = '家长验证',
  String message = '此操作需要输入内容过滤关闭密码。',
  String confirmLabel = '验证',
}) async {
  if (!app.contentFilter.hasPassword) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (_) => _VerifyFilterPasswordDialog(
      settings: app.contentFilter,
      title: title,
      message: message,
      confirmLabel: confirmLabel,
    ),
  );
  return ok == true;
}

/// 编辑屏蔽关键词。过滤开启时改关键词等于改变过滤效果，同样需要密码。
Future<void> editContentFilterKeywords(BuildContext context) async {
  final app = AppScope.of(context);
  if (app.contentFilter.enabled && app.contentFilter.hasPassword) {
    final verified = await showDialog<bool>(
      context: context,
      builder: (_) => _VerifyFilterPasswordDialog(
        settings: app.contentFilter,
        title: '修改 R18 过滤规则',
        message: '修改屏蔽关键词需要输入开启过滤时设置的密码。',
        confirmLabel: '继续修改',
      ),
    );
    if (verified != true || !context.mounted) return;
  }
  final result = await showDialog<List<String>>(
    context: context,
    builder: (_) =>
        _ContentFilterKeywordsDialog(initial: app.contentFilter.keywords),
  );
  if (result == null) return;
  await app.setContentFilter(app.contentFilter.copyWith(keywords: result));
  if (context.mounted) {
    _snack(
      context,
      result.isEmpty
          ? '已清空屏蔽关键词（恢复默认词可重新启用）'
          : '已保存 ${result.length} 个屏蔽关键词'
                '${app.contentFilter.enabled ? '' : '；开启「屏蔽 R18 / 成人内容」后生效'}',
    );
  }
}

class _SetFilterPasswordDialog extends StatefulWidget {
  const _SetFilterPasswordDialog();

  @override
  State<_SetFilterPasswordDialog> createState() =>
      _SetFilterPasswordDialogState();
}

class _SetFilterPasswordDialogState extends State<_SetFilterPasswordDialog> {
  final _passwordCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  String _error = '';

  @override
  void dispose() {
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final password = _passwordCtrl.text;
    if (password.length < contentFilterPasswordMinLength) {
      setState(() => _error = '密码至少 $contentFilterPasswordMinLength 位');
      return;
    }
    if (password != _confirmCtrl.text) {
      setState(() => _error = '两次输入的密码不一致');
      return;
    }
    Navigator.of(context).pop(password);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('设置关闭密码'),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'R18 过滤开启后，关闭过滤需要输入此密码。请设置一个孩子不知道的密码。',
              style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passwordCtrl,
              autofocus: true,
              obscureText: true,
              decoration: InputDecoration(
                labelText: '密码（至少 $contentFilterPasswordMinLength 位）',
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _confirmCtrl,
              obscureText: true,
              decoration: const InputDecoration(labelText: '再次输入密码'),
              onSubmitted: (_) => _submit(),
            ),
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('开启过滤')),
      ],
    );
  }
}

class _VerifyFilterPasswordDialog extends StatefulWidget {
  const _VerifyFilterPasswordDialog({
    required this.settings,
    this.title = '关闭 R18 过滤',
    this.message = '请输入开启过滤时设置的关闭密码。',
    this.confirmLabel = '关闭过滤',
  });
  final ContentFilterSettings settings;
  final String title;
  final String message;
  final String confirmLabel;

  @override
  State<_VerifyFilterPasswordDialog> createState() =>
      _VerifyFilterPasswordDialogState();
}

class _VerifyFilterPasswordDialogState
    extends State<_VerifyFilterPasswordDialog> {
  final _controller = TextEditingController();
  String _error = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.settings.verifyPassword(_controller.text)) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() => _error = '密码不正确');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.message,
              style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(labelText: '关闭密码'),
              onSubmitted: (_) => _submit(),
            ),
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}

class _ContentFilterKeywordsDialog extends StatefulWidget {
  const _ContentFilterKeywordsDialog({required this.initial});
  final List<String> initial;

  @override
  State<_ContentFilterKeywordsDialog> createState() =>
      _ContentFilterKeywordsDialogState();
}

class _ContentFilterKeywordsDialogState
    extends State<_ContentFilterKeywordsDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial.join('\n'),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('R18 屏蔽关键词'),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '每行一个关键词（也可用逗号分隔），不区分大小写；命中片名、备注、类型、地区、标签或来源名称即隐藏，分类名命中也会从分类栏隐藏。',
              style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: '屏蔽关键词',
                hintText: 'R18\n18禁\n成人',
                alignLabelWithHint: true,
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => setState(
                  () => _controller.text = defaultContentFilterKeywords.join(
                    '\n',
                  ),
                ),
                child: const Text('恢复默认词'),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(
            context,
          ).pop(normalizeContentFilterKeywords(_controller.text.split('\n'))),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
