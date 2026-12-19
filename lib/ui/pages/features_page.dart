import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../app.dart';
import '../../core/app_variant.dart';
import '../../models/user_data.dart';
import '../../services/lan/lan_discovery.dart';
import '../../state/app_state.dart';
import '../widgets/boss_key_dialog.dart';
import '../widgets/content_filter_panel.dart';
import '../widgets/drive_share_push.dart';
import '../widgets/glass.dart';
import '../widgets/watch_party_panel.dart';

/// 功能页：集中放置「一次设置、长期生效」的功能开关。
///
/// 之所以从设置页里独立出一个顶部导航页：设置页收纳的是「配置」（订阅、外观、
/// 网盘…），而内容过滤 / 无痕 / 老板键 / 性能这类功能是**日常会用到、状态需要
/// 一眼看到**的，埋在设置第三层折叠里既不好找也不好确认是否生效。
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
                  title: '推送',
                  icon: Icons.send_rounded,
                  trailing: Text(
                    driveSharePushStatus(app),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.send_rounded,
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.72,
                      ),
                    ),
                    title: const Text('推送播放'),
                    subtitle: const Text(
                      '支持 HTTP(S) 视频直链、夸克 / UC / 百度网盘分享；'
                      '只读分享，不转存、不写入网盘',
                    ),
                    onTap: () => showDriveSharePushDialog(context, app),
                  ),
                ),
                const SizedBox(height: 16),
                if (!kIsWeb &&
                    defaultTargetPlatform == TargetPlatform.windows) ...[
                  _FeatureCard(
                    title: '预加载下一集',
                    icon: Icons.skip_next_rounded,
                    trailing: Text(
                      app.playerSettings.preloadNext ? '已开启' : '已关闭',
                      style: theme.textTheme.labelSmall,
                    ),
                    child: SwitchListTile.adaptive(
                      value: app.playerSettings.preloadNext,
                      onChanged: (v) => app.setPlayerSettings(
                        app.playerSettings.copyWith(preloadNext: v),
                      ),
                      title: const Text('提前缓存下一集首个分片'),
                      subtitle: const Text(
                        '需开启自动连播和边播边缓存。播放到 80% 后开始预取，仅支持 CMS 单码率 HLS 点播直链。',
                      ),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                _FeatureCard(
                  title: '网盘免登录直链',
                  icon: Icons.cloud_off_rounded,
                  trailing: Text(
                    app.playerSettings.driveGuestLinks ? '已开启' : '已关闭',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: app.playerSettings.driveGuestLinks
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile.adaptive(
                        value: app.playerSettings.driveGuestLinks,
                        onChanged: (v) => app.setPlayerSettings(
                          app.playerSettings.copyWith(driveGuestLinks: v),
                        ),
                        title: const Text('免登录解析夸克 / UC 分享'),
                        subtitle: const Text(
                          '没绑定网盘账号时，用游客身份直接解析分享并播放；'
                          '只读分享，不转存、不写入网盘',
                        ),
                        contentPadding: EdgeInsets.zero,
                      ),
                      Text(
                        '游客直链按连接限速更狠（单连接可能只有 100KB/s 级），'
                        '大文件容易缓冲；接口无保障，随时可能失效。'
                        '已绑定账号时仍优先走账号链路与蜘蛛多线程取流，游客只做兜底。',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.5,
                          ),
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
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
                const SizedBox(height: 16),
                _FeatureCard(
                  title: '无痕模式',
                  icon: Icons.visibility_off_outlined,
                  trailing: Text(
                    app.playerSettings.incognito ? '已开启' : '已关闭',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: app.playerSettings.incognito
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface.withValues(alpha: 0.6),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: SwitchListTile.adaptive(
                    value: app.playerSettings.incognito,
                    onChanged: (v) => app.setPlayerSettings(
                      app.playerSettings.copyWith(incognito: v),
                    ),
                    title: const Text('无痕模式'),
                    subtitle: const Text(
                      '所有播放都不写入观看历史、不保存断点进度；'
                      '播放器内仍可对单次播放临时关闭',
                    ),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                if (!kMisaTv) ...[
                  const SizedBox(height: 16),
                  _FeatureCard(
                    title: '老板键',
                    icon: Icons.keyboard_outlined,
                    trailing: Text(
                      bossKeyLabel(app.playerSettings.bossKey),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: isBossKeySet(app.playerSettings.bossKey)
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurface.withValues(
                                alpha: 0.6,
                              ),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        Icons.keyboard_outlined,
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.72,
                        ),
                      ),
                      title: const Text('老板键'),
                      subtitle: Text(
                        isBossKeySet(app.playerSettings.bossKey)
                            ? '${bossKeyLabel(app.playerSettings.bossKey)}'
                                  ' · 暂停视频并收进托盘；沉浸观影模式下不生效'
                            : '未设置 · 默认不占用任何全局热键，点此选择组合',
                      ),
                      onTap: () => openBossKeySettings(context, app),
                    ),
                  ),
                ],
                if (!kIsWeb) ...[
                  const SizedBox(height: 16),
                  _FeatureCard(
                    title: '性能',
                    icon: Icons.speed_rounded,
                    trailing: Text(
                      app.playerSettings.jsWorkerPool ||
                              app.playerSettings.keepSpiderHosts
                          ? '已开启'
                          : '默认',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.6,
                        ),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    child: _PerformanceSection(app: app),
                  ),
                ],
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
///
/// **默认折叠**：和设置页的分类一样，点标题栏展开 / 收起；折叠时只留标题与
/// 右侧状态摘要（已开启 / 已关闭 / 房主 …），状态仍然一眼可见。
class _FeatureCard extends StatefulWidget {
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
  State<_FeatureCard> createState() => _FeatureCardState();
}

class _FeatureCardState extends State<_FeatureCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return GlassPanel(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
      borderRadius: 24,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 10, 0, 6),
              child: Row(
                children: [
                  Icon(widget.icon, size: 20, color: theme.colorScheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  ?widget.trailing,
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(
                      Icons.expand_more_rounded,
                      size: 20,
                      color: theme.colorScheme.onSurface.withValues(
                        alpha: 0.65,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_expanded) ...[const Divider(height: 12), widget.child],
        ],
      ),
    );
  }
}

/// 性能调参：JS 蜘蛛并行 / 常驻 JVM 保温 / 每个 JAR 源的 JVM 上限。
///
/// 从设置页搬过来：三项都是「开了就长期生效、且会影响内存占用」的开关，
/// 状态需要一眼可见，而不是埋在设置第三层折叠里。
class _PerformanceSection extends StatelessWidget {
  const _PerformanceSection({required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          value: app.playerSettings.jsWorkerPool,
          onChanged: (v) => app.setPlayerSettings(
            app.playerSettings.copyWith(jsWorkerPool: v),
          ),
          title: const Text('JS 蜘蛛并行（实验）'),
          subtitle: const Text(
            '多 JS 源同时搜索 / 浏览时最多使用 3 个 QuickJS 执行器，'
            '避免所有请求排在一个 isolate 里；更占内存，默认关闭',
          ),
          contentPadding: EdgeInsets.zero,
        ),
        Text(
          '开启后每个执行器使用独立的脚本本地存储文件。'
          '如果某个 JS 源依赖 local 里的长期状态，切换开关后可能需要重新初始化一次。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
            height: 1.5,
          ),
        ),
        const Divider(height: 24),
        SwitchListTile.adaptive(
          value: app.playerSettings.keepSpiderHosts,
          onChanged: (v) => app.setPlayerSettings(
            app.playerSettings.copyWith(keepSpiderHosts: v),
          ),
          title: const Text('常驻 JVM 保温（实验）'),
          subtitle: const Text(
            '搜索 / 浏览结束后保留 JVM 取数进程 2 分钟，减少再次冷启动；'
            '更占内存，默认关闭',
          ),
          contentPadding: EdgeInsets.zero,
        ),
        const Divider(height: 24),
        _SpiderPoolSizeTile(app: app),
      ],
    );
  }
}

/// 每个 JAR 源最多起几只常驻 JVM。
///
/// 取值只有 8 档，用滑杆而不是输入框：滑动比输入更省事，也不会输错。
/// 调大能减少排队，代价是每只 JVM 约 16–128 MB。
class _SpiderPoolSizeTile extends StatelessWidget {
  const _SpiderPoolSizeTile({required this.app});

  final AppState app;

  static const _max = 8;

  String _hint(int value) {
    if (value <= 1) return '最省内存：所有 JAR 请求排队串行，慢但稳';
    if (value <= 3) return '默认：兼顾内存与并行度';
    if (value <= 5) return '并行更好：JAR 源多时更快，内存占用上升';
    return '最大并行：适合 JAR 源多、内存充裕的机器';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final value = app.playerSettings.spiderPoolSize;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '每个 JAR 源的常驻 JVM 上限',
                style: theme.textTheme.titleSmall,
              ),
            ),
            Text(
              '$value 只',
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          '多个 JAR 源同时搜索时，每个源最多起这么多取数进程。'
          '调大能减少排队，但每只进程约占 16–128 MB 内存。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
            height: 1.5,
          ),
        ),
        Slider(
          value: value.toDouble(),
          min: 1,
          max: _max.toDouble(),
          divisions: _max - 1,
          label: '$value',
          onChanged: (v) => app.setPlayerSettings(
            app.playerSettings.copyWith(spiderPoolSize: v.round()),
          ),
        ),
        Text(
          _hint(value),
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
          ),
        ),
      ],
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
