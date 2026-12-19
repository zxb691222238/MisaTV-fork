import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../app.dart';
import '../../core/errors/app_error.dart';
import '../../services/webdav/dav_service.dart';
import '../../services/sync/subscription_links.dart';
import '../../state/app_state.dart';
import '../widgets/app_title_bar.dart';

/// 多端同步：WebDAV 双向同步 + 局域网同步。
class SyncPage extends StatefulWidget {
  const SyncPage({super.key});

  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> {
  final TextEditingController _device = TextEditingController();
  final TextEditingController _path = TextEditingController();
  bool _seeded = false;
  bool _busy = false;
  String _error = '';
  String? _serverId;
  List<String> _addresses = const [];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    if (!_seeded) {
      _seeded = true;
      _device.text = app.syncSettings.deviceName;
      _path.text = app.syncSettings.remotePath;
      if (app.lanServer.running) _loadAddresses(app);
    }
    // 服务器选择每次依赖变化都校正一次：设置页刚添加/删除 WebDAV 后，
    // 同步页要立刻能点「立即同步」，而不是卡在「请先选择一个服务器」。
    final saved = app.syncSettings.davServerId;
    final servers = app.davService.servers;
    final current = _serverId;
    final valid = current != null && servers.any((s) => s.id == current);
    if (!valid) {
      _serverId = servers.any((s) => s.id == saved)
          ? saved
          : (servers.isEmpty ? null : servers.first.id);
    }
  }

  @override
  void dispose() {
    _device.dispose();
    _path.dispose();
    super.dispose();
  }

  Future<void> _loadAddresses(AppState app) async {
    final list = await app.lanSyncAddresses();
    if (!mounted) return;
    setState(() => _addresses = list);
  }

  String _describe(Object error) {
    // WebDAV 的 DavException 已经写清了「401 / 403 / 409 / 超时」等具体原因，
    // 直接展示，别再被通用错误分类改写成「网盘 / 站点凭据」。
    if (error is AppException ||
        error is FormatException ||
        error is DavException) {
      return '$error';
    }
    return describeAppError(error).message;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _saveDevice(AppState app) async {
    await app.saveSyncSettings(
      app.syncSettings.copyWith(deviceName: _device.text.trim()),
    );
    _toast('设备名已保存');
  }

  Future<void> _transferLinks(
    AppState app,
    String serverId, {
    required bool upload,
  }) async {
    final sync = SubscriptionLinks(app.davService, serverId, _path.text);
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final local = SubscriptionLinks.local(app.profiles);
      final choices = upload ? local : await sync.read();
      if (!upload) choices.removeWhere((url, _) => local.containsKey(url));
      if (!mounted) return;
      if (choices.isEmpty) {
        _toast(upload ? '没有可上传的 HTTP(S) 订阅，已排除含账号密码的地址' : '远端没有本机缺少的订阅');
        return;
      }
      final entries = choices.entries.toList();
      final picked = <String>{};
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: Text(upload ? '上传订阅链接' : '导入远端订阅'),
            content: SizedBox(
              width: 480,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    upload
                        ? '仅上传所选名称和完整地址，保留远端其他条目。链接可能含访问令牌，请只使用可信的私人 WebDAV。'
                        : '仅列出本机没有的链接。导入会访问所选地址，请只选择可信来源。',
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: entries.length,
                      itemBuilder: (_, index) {
                        final entry = entries[index];
                        return CheckboxListTile(
                          value: picked.contains(entry.key),
                          title: Text(entry.value),
                          subtitle: Text(entry.key),
                          onChanged: (value) => update(() {
                            if (value == true) {
                              picked.add(entry.key);
                            } else {
                              picked.remove(entry.key);
                            }
                          }),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: picked.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: Text(upload ? '上传' : '导入'),
              ),
            ],
          ),
        ),
      );
      if (!mounted || ok != true) return;
      if (upload) {
        await sync.upload({for (final url in picked) url: choices[url]!});
        _toast('已上传 ${picked.length} 条订阅链接');
      } else {
        var imported = 0;
        final failed = <String>[];
        for (final url in picked) {
          if (!mounted) return;
          try {
            await app.importFromUrl(url, name: choices[url]);
            imported++;
          } catch (_) {
            failed.add(choices[url]!);
          }
        }
        if (!mounted) return;
        _toast('已导入 $imported 条订阅');
        if (failed.isNotEmpty) {
          setState(() => _error = '导入失败：${failed.join('、')}');
        }
      }
    } catch (error) {
      if (mounted) setState(() => _error = _describe(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncWebDav(AppState app) async {
    // _serverId 一般已在 didChangeDependencies 里自动选好；这里再兜底取第一个，
    // 避免「明明只有一个服务器，却提示请先选择」。
    final serverId =
        _serverId ??
        (app.davService.servers.isEmpty
            ? null
            : app.davService.servers.first.id);
    if (serverId == null) {
      _toast('请先在「设置 → 网盘与数据 → WebDAV」添加服务器');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final report = await app.syncViaWebDav(
        serverId: serverId,
        remotePath: _path.text,
      );
      if (!mounted) return;
      // 远端路径会被归一（补前导 /、去尾 /），回填成真正落库的值。
      _path.text = app.syncSettings.remotePath;
      _toast('${report.summary}${report.pushed ? '，已写回远端' : ''}');
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _describe(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleLan(AppState app, bool enabled) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      if (enabled) {
        await app.startLanSyncServer();
        await _loadAddresses(app);
      } else {
        await app.stopLanSyncServer();
        if (mounted) setState(() => _addresses = const []);
      }
    } catch (e) {
      if (mounted) setState(() => _error = _describe(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncFromLan(AppState app) async {
    final url = TextEditingController();
    final token = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('从其他设备同步'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: url,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '对方设备地址',
                  hintText: '192.168.1.10:9979',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: token,
                decoration: const InputDecoration(
                  labelText: '对方配对码',
                  hintText: '在对方「多端同步」页查看',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('开始同步'),
          ),
        ],
      ),
    );
    final target = url.text.trim();
    final code = token.text.trim();
    url.dispose();
    token.dispose();
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final report = await app.syncViaLan(baseUrl: target, token: code);
      if (!mounted) return;
      _toast(report.summary);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _describe(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final app = AppScope.of(context);
    final settings = app.syncSettings;
    final servers = app.davService.servers;
    final selectedServer = servers.any((s) => s.id == _serverId)
        ? _serverId
        : null;
    final running = app.lanServer.running;

    return Scaffold(
      appBar: AppBar(
        title: const Text('多端同步'),
        actions: [
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          const WindowChromeButtons(),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
        children: [
          Text(
            '同步观看历史、收藏与片头片尾设置。历史使用版本号 + 墓碑合并，'
            '删除与清空不会被另一台设备的旧数据复活；收藏与片头片尾按更新时间取新。'
            '订阅的自定义名称同样按修改时间取新，只同步「链接 → 名称」，'
            '不会自动导入对方独有的订阅。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.68),
            ),
          ),
          if (_error.isNotEmpty) ...[
            const SizedBox(height: 12),
            _ErrorBanner(message: _error),
          ],
          const SizedBox(height: 16),
          _SectionCard(
            title: '本机',
            icon: Icons.devices_other_rounded,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _device,
                      decoration: const InputDecoration(
                        labelText: '设备名',
                        hintText: '留空则使用系统主机名',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.tonal(
                    onPressed: () => _saveDevice(app),
                    child: const Text('保存'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _CopyRow(
                label: '局域网配对码',
                value: settings.lanToken,
                onCopy: () => _copy(settings.lanToken),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'WebDAV 同步',
            icon: Icons.cloud_sync_outlined,
            children: [
              if (servers.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '还没有 WebDAV 服务器。请到「设置 → 网盘与数据 → WebDAV」添加。',
                    style: theme.textTheme.bodySmall,
                  ),
                )
              else
                DropdownButtonFormField<String>(
                  // FormField 只在创建时读取 initialValue；自动选中/切换服务器
                  // 时用 key 重建，保证下拉框显示的就是真正会同步的那台。
                  key: ValueKey(
                    'dav-${selectedServer ?? '-'}-${servers.length}',
                  ),
                  initialValue: selectedServer,
                  decoration: const InputDecoration(labelText: '服务器'),
                  items: [
                    for (final server in servers)
                      DropdownMenuItem(
                        value: server.id,
                        child: Text(
                          server.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => setState(() => _serverId = value),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: _path,
                decoration: const InputDecoration(
                  labelText: '远端文件路径',
                  hintText: '/MisaTV/sync.json',
                ),
              ),
              const SizedBox(height: 8),
              Text(
                settings.lastSyncAt > 0
                    ? '上次同步：${_formatTime(settings.lastSyncAt)}'
                    : '还没有同步过',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.60),
                ),
              ),
              const SizedBox(height: 8),
              if (selectedServer != null)
                Wrap(
                  children: [
                    TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _transferLinks(
                              app,
                              selectedServer,
                              upload: true,
                            ),
                      icon: const Icon(Icons.cloud_upload_outlined),
                      label: const Text('上传订阅链接'),
                    ),
                    TextButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _transferLinks(
                              app,
                              selectedServer,
                              upload: false,
                            ),
                      icon: const Icon(Icons.cloud_download_outlined),
                      label: const Text('导入远端订阅'),
                    ),
                  ],
                ),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: _busy || servers.isEmpty
                      ? null
                      : () => _syncWebDav(app),
                  icon: const Icon(Icons.sync_rounded),
                  label: const Text('立即同步'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: '局域网同步',
            icon: Icons.lan_rounded,
            children: [
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: running,
                onChanged: _busy ? null : (v) => _toggleLan(app, v),
                title: const Text('开启局域网同步服务'),
                subtitle: Text(
                  running
                      ? '端口 ${app.lanServer.port} · 其他设备可用配对码连接'
                      : '开启后其他设备可在同一 Wi-Fi 下同步（不做公网映射）',
                ),
              ),
              if (running) ...[
                const SizedBox(height: 4),
                Text(
                  _addresses.isEmpty
                      ? '正在获取本机地址…'
                      : '本机地址：${_addresses.map((e) => '$e:${app.lanServer.port}').join('、')}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.70),
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonalIcon(
                    onPressed: _busy ? null : () => _syncFromLan(app),
                    icon: const Icon(Icons.download_rounded),
                    label: const Text('从其他设备同步'),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: '设备流转',
            icon: Icons.devices_rounded,
            children: [
              Text(
                '在播放器里点「流转」，选择同一局域网的另一台 MisaTV，'
                '就能把正在看的这一集推过去接着播。',
                style: theme.textTheme.bodySmall?.copyWith(height: 1.6),
              ),
              const SizedBox(height: 8),
              Text(
                '· 像投屏一样是一次性操作：点一次用一次，不常驻后台广播。\n'
                '· 推送方会自动退出播放器；本机会在对方点流转时被临时发现。\n'
                '· 只传「播放地址 + 片名/集数」，不传订阅与账号凭据。\n'
                '· 接收方播完退出后，若已配置 WebDAV 同步，会自动同步一次'
                '观看历史，方便其他设备续播。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                  height: 1.7,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '提示：「一起看」复用这里的局域网服务，房间码在播放器里创建后显示。',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
            ),
          ),
        ],
      ),
    );
  }

  void _copy(String text) {
    if (text.trim().isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    _toast('已复制');
  }

  static String _formatTime(int ms) {
    final time = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.icon,
    required this.children,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text(title, style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _CopyRow extends StatelessWidget {
  const _CopyRow({
    required this.label,
    required this.value,
    required this.onCopy,
  });

  final String label;
  final String value;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        SizedBox(
          width: 110,
          child: Text(label, style: theme.textTheme.bodySmall),
        ),
        Expanded(
          child: SelectableText(
            value.isEmpty ? '—' : value,
            style: theme.textTheme.bodyMedium,
          ),
        ),
        IconButton(
          tooltip: '复制',
          onPressed: value.isEmpty ? null : onCopy,
          icon: const Icon(Icons.copy_rounded, size: 18),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.error_outline_rounded,
            size: 18,
            color: theme.colorScheme.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
