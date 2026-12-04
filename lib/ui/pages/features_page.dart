import 'package:flutter/material.dart';

import '../../app.dart';
import '../../services/lan/lan_discovery.dart';
import '../../state/app_state.dart';
import '../widgets/content_filter_panel.dart';
import '../widgets/glass.dart';
import '../widgets/watch_party_panel.dart';

/// 功能页：集中放置「一次设置、长期生效」的功能开关。
///
/// 之所以从设置页里独立出一个顶部导航页：设置页收纳的是「配置」（订阅、外观、
/// 网盘、快捷键…），而内容过滤这类功能是**日常会用到、状态需要一眼看到**的，
/// 埋在设置第三层折叠里既不好找也不好确认是否生效。
///
/// 目前只有内容过滤一项，后续同类功能（实施清单里的「功能」）都放这里。
class FeaturesPage extends StatelessWidget {
  const FeaturesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 760;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                narrow ? 18 : 28,
                8,
                narrow ? 18 : 28,
                120,
              ),
              children: [
                Text(
                  '功能',
                  style: theme.textTheme.headlineSmall?.copyWith(fontSize: 26),
                ),
                const SizedBox(height: 3),
                Text(
                  '这里的功能一次设置、长期生效，状态一眼可见',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                ),
                const SizedBox(height: 18),
                _FeatureCard(
                  title: '一起看',
                  icon: Icons.groups_rounded,
                  trailing: ListenableBuilder(
                    listenable: app.watchParty,
                    builder: (context, _) => Text(
                      app.watchParty.active
                          ? (app.watchParty.hosting ? '房主' : '观众')
                          : '未组队',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: app.watchParty.active
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurface.withValues(
                                alpha: 0.6,
                              ),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  child: WatchPartyPanel(app: app),
                ),
                const SizedBox(height: 16),
                _FeatureCard(
                  title: '接收设备流转',
                  icon: Icons.cast_connected_rounded,
                  trailing: Text(
                    app.flowReceiveEnabled ? '已开启' : '已关闭',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: app.flowReceiveEnabled
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: _FlowReceiveSection(app: app),
                ),
                const SizedBox(height: 16),
                _FeatureCard(
                  title: '内容过滤',
                  icon: Icons.shield_outlined,
                  trailing: Text(
                    app.contentFilter.enabled ? '已开启' : '已关闭',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: app.contentFilter.enabled
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: ContentFilterSection(app: app),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 功能区卡片：与设置页的 _SettingsCard 同一套玻璃拟态，但属于本页私有，
/// 不复用设置页的私有 part（那会把整棵设置页拖进功能页的编译单元）。
class _FeatureCard extends StatelessWidget {
  const _FeatureCard({
    required this.title,
    required this.icon,
    required this.child,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
      borderRadius: 24,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 10, 0, 6),
            child: Row(
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          const Divider(height: 12),
          child,
        ],
      ),
    );
  }
}

/// 接收设备流转：本机是否接受别的设备推过来的播放。
///
/// 与播放器里的「流转」按钮方向相反 —— 那个是**推送**（需要打开播放器，
/// 因为要有「正在播的这一集」），这里是**接收**（只需要一个局域网端点）。
/// 地址只在本机展示，用于在同一网段里确认对方填对了目标。
class _FlowReceiveSection extends StatefulWidget {
  const _FlowReceiveSection({required this.app});

  final AppState app;

  @override
  State<_FlowReceiveSection> createState() => _FlowReceiveSectionState();
}

class _FlowReceiveSectionState extends State<_FlowReceiveSection> {
  List<String> _addresses = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadAddresses();
  }

  Future<void> _loadAddresses() async {
    if (!widget.app.flowReceiveEnabled) return;
    try {
      final list = await widget.app.lanSyncAddresses();
      if (mounted) setState(() => _addresses = list);
    } catch (_) {
      // 拿不到网卡列表时只显示提示，不影响开关
    }
  }

  Future<void> _toggle(bool enabled) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.app.setFlowReceiveEnabled(enabled);
      if (!enabled) {
        setState(() => _addresses = const []);
      } else {
        await _loadAddresses();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('切换接收流转失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editDeviceName() async {
    var draft = widget.app.syncSettings.deviceName;
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('设备名'),
        content: TextFormField(
          initialValue: draft,
          autofocus: true,
          maxLength: 32,
          decoration: const InputDecoration(
            labelText: '局域网里显示的名字',
            helperText: '留空则使用系统主机名',
          ),
          onChanged: (text) => draft = text,
          onFieldSubmitted: (text) => Navigator.of(ctx).pop(text),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(draft),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (value == null) return;
    await widget.app.setDeviceName(value);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = widget.app.flowReceiveEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          value: enabled,
          onChanged: _busy ? null : _toggle,
          title: const Text('允许其他设备推送到本机'),
          subtitle: const Text(
            '开启后本机会在局域网里可见，对方在播放器里点「流转」即可把当前这一集推过来；'
            '推送过来会直接开始播放，正在播放时会先询问',
          ),
          contentPadding: EdgeInsets.zero,
        ),
        const Divider(height: 20),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            Icons.badge_rounded,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
          ),
          title: const Text('设备名'),
          subtitle: Text(
            '${widget.app.syncDeviceName}'
            '${widget.app.syncSettings.deviceName.trim().isEmpty ? '（系统主机名）' : ''}',
          ),
          trailing: TextButton(
            onPressed: _editDeviceName,
            child: const Text('修改'),
          ),
          onTap: _editDeviceName,
        ),
        const Divider(height: 20),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            Icons.lan_rounded,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.72),
          ),
          title: const Text('本机地址'),
          subtitle: Text(
            enabled
                ? (_addresses.isEmpty
                      ? '正在获取…'
                      : '${_addresses.first}:${widget.app.lanServer.port} · '
                            '设备名 ${widget.app.syncDeviceName}\n'
                            'UDP ${LanDiscovery.discoveryPort} '
                            '${widget.app.flowReady ? '已就绪' : '未就绪（其他设备可能找不到本机）'}')
                : '接收已关闭，其他设备找不到本机',
          ),
          isThreeLine: enabled && _addresses.isNotEmpty,
          trailing: enabled
              ? IconButton(
                  tooltip: '刷新',
                  onPressed: _loadAddresses,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                )
              : null,
        ),
        const Divider(height: 20),
        Text(
          '设备发现走 UDP 9981，流转请求走局域网 HTTP，只在本网段可达。'
          '接收不需要打开播放器；推送需要先在播放器里打开要流转的那一集。'
          '若对方找不到本机，检查两台设备是否在同一网段，以及防火墙是否放行。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
            height: 1.5,
          ),
        ),
      ],
    );
  }
}
