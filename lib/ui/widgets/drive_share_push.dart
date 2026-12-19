import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/logging/app_log.dart';
import '../../models/vod.dart';
import '../../services/drive/baidu_native.dart';
import '../../services/drive/drive_descriptor.dart';
import '../../services/drive/quark_guest.dart';
import '../../services/drive/quark_native.dart';
import '../../services/drive/uc_guest.dart';
import '../../services/drive/uc_native.dart';
import '../../state/app_state.dart';
import '../raw_play.dart';

/// 支持 HTTP(S) 媒体直链和已适配的网盘分享。
///
/// 复用播放器里已有的「免转存」原生解链（[resolveQuarkDirect] /
/// [resolveUcDirect] / [resolveBaiduDirect]），只读分享、不转存、不写用户网盘；
/// 拿到直链后走 [openRawPlayback] 的一次性会话，不进历史。
Future<void> showDriveSharePushDialog(
  BuildContext context,
  AppState app,
) async {
  var draft = '';
  final text = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('推送播放'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            autofocus: true,
            maxLines: 3,
            minLines: 1,
            decoration: const InputDecoration(
              labelText: '视频直链或网盘分享链接',
              hintText: 'https://example.com/video.m3u8',
            ),
            onChanged: (value) => draft = value,
            onFieldSubmitted: (value) => Navigator.of(ctx).pop(value),
          ),
          const SizedBox(height: 14),
          // 账号绑定状态：粘贴之前就知道哪家能用、哪家要先登录。
          DriveBindStatus(app: app),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        TextButton.icon(
          onPressed: () async {
            final data = await Clipboard.getData(Clipboard.kTextPlain);
            if (!ctx.mounted || ModalRoute.of(ctx)?.isCurrent != true) return;
            final value = data?.text?.trim() ?? '';
            if (value.isEmpty) {
              ScaffoldMessenger.of(ctx)
                  .showSnackBar(const SnackBar(content: Text('剪贴板中没有链接')));
              return;
            }
            Navigator.of(ctx).pop(value);
          },
          icon: const Icon(Icons.content_paste_rounded),
          label: const Text('粘贴并播放'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(draft),
          child: const Text('播放'),
        ),
      ],
    ),
  );
  final link = (text ?? '').trim();
  if (link.isEmpty || !context.mounted) return;
  await playDriveShare(context, app, link);
}

/// 推送支持的网盘与各自是否已绑定账号。
List<({String provider, String label, bool bound})> driveSharePushProviders(
  AppState app,
) => [
  for (final provider in const ['quark', 'uc', 'baidu'])
    (
      provider: provider,
      label: _labelOf(provider),
      bound: (app.driveTokens[provider] ?? '').trim().isNotEmpty,
    ),
];

/// 推送弹窗里的账号绑定状态：逐家标出「已绑定 / 未绑定」。
class DriveBindStatus extends StatelessWidget {
  const DriveBindStatus({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final providers = driveSharePushProviders(app);
    final anyBound = providers.any((p) => p.bound);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final provider in providers)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color:
                      (provider.bound
                              ? theme.colorScheme.primary
                              : theme.colorScheme.error)
                          .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      provider.bound
                          ? Icons.check_circle_rounded
                          : Icons.error_outline_rounded,
                      size: 15,
                      color: provider.bound
                          ? theme.colorScheme.primary
                          : theme.colorScheme.error,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '${provider.label} ${provider.bound ? '已绑定' : '未绑定'}',
                      style: theme.textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          app.playerSettings.driveGuestLinks
              ? '未绑定的夸克 / UC 会走「免登录直链」（较慢、可能失效）；百度仍需登录。'
              : anyBound
              ? '未绑定的网盘分享会被拒绝；绑定入口在「设置 → 网盘与下载」。'
              : '还没有绑定任何网盘账号：到「设置 → 网盘与下载」登录后才能解析分享链接。',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

/// 保留原始签名查询串。支持没有扩展名的流地址，不接收本地路径或带账号的地址。
String? directPushUrl(String input) {
  final text = input.trim();
  if (RegExp(r'[\s\x00-\x1F\\]').hasMatch(text)) return null;
  final uri = Uri.tryParse(text);
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      _providerOf(text) != null ||
      isLikelyVideoPage(text)) {
    return null;
  }
  return text;
}

/// 解析分享链接并播放；失败时把原因告诉用户。返回是否成功起播。
Future<bool> playDriveShare(
  BuildContext context,
  AppState app,
  String text,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final provider = _providerOf(text);
  if (provider == null) {
    final direct = directPushUrl(text);
    if (direct != null) {
      await openRawPlayback(
        context,
        title: '直链播放',
        subtitle: '推送',
        episodes: [Episode(name: '视频', url: direct)],
        sourceKey: 'direct-push',
        flag: '推送',
        forceEmbedded: true,
      );
      return true;
    }
    messenger.showSnackBar(
      const SnackBar(content: Text('请提供 HTTP(S) 视频直链或夸克、UC、百度网盘分享链接')),
    );
    return false;
  }
  final cookie = (app.driveTokens[provider] ?? '').trim();
  // 免登录直链：功能页开关打开时，未绑定的夸克 / UC 走游客取链（百度不支持）。
  final guest =
      cookie.isEmpty &&
      app.playerSettings.driveGuestLinks &&
      provider != 'baidu';
  if (cookie.isEmpty && !guest) {
    messenger.showSnackBar(
      SnackBar(content: Text('未绑定${_labelOf(provider)}账号，请先到「设置 → 网盘与下载」登录')),
    );
    return false;
  }

  // 解链要几秒（要向网盘申请分享令牌再列目录）：给一个不可取消的进度弹窗，
  // 否则用户会以为点了没反应。
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  );
  late final NativeDriveLink link;
  try {
    link = switch (provider) {
      'baidu' => await resolveBaiduDirect(text, cookie: cookie),
      'uc' =>
        guest
            ? await resolveUcGuest(text)
            : await resolveUcDirect(text, cookie: cookie),
      _ =>
        guest
            ? await resolveQuarkGuest(text)
            : await resolveQuarkDirect(text, cookie: cookie),
    };
  } finally {
    if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
  }
  if (!context.mounted) return false;
  if (!link.ok || link.url.trim().isEmpty) {
    AppLog.w('drive', '推送解链失败（$provider）：${link.reason}');
    messenger.showSnackBar(
      SnackBar(
        content: Text('解链失败：${link.reason.isEmpty ? '未知原因' : link.reason}'),
      ),
    );
    return false;
  }
  AppLog.i('drive', '推送解链成功（$provider${guest ? '·免登录' : ''}）');
  // 游客直链必须经中继补 UA 且不带账号 Cookie：这里先包好中继地址，
  // 播放器拿到的就是已经带 `ng` 标记的地址。
  final prepared = app.preparePlay(
    PlayResult(url: link.url, headers: link.headers, guest: guest),
  );
  await openRawPlayback(
    context,
    title: '网盘推送 · ${_labelOf(provider)}',
    subtitle: '网盘分享',
    episodes: [Episode(name: '分享资源', url: prepared.url)],
    flag: '推送',
    headers: prepared.headers,
    sourceKey: 'drive-push',
    forceEmbedded: true,
  );
  return true;
}

/// 功能页卡片右侧的状态摘要：哪些网盘账号已绑定。
String driveSharePushStatus(AppState app) {
  final bound = <String>[
    for (final provider in const ['quark', 'uc', 'baidu'])
      if ((app.driveTokens[provider] ?? '').trim().isNotEmpty)
        _labelOf(provider),
  ];
  return bound.isEmpty ? '未绑定账号' : '已绑定 ${bound.join(' / ')}';
}

String? _providerOf(String text) {
  if (looksLikeBaiduShare(text)) return 'baidu';
  if (looksLikeUcShare(text)) return 'uc';
  if (looksLikeQuarkShare(text)) return 'quark';
  return null;
}

String _labelOf(String provider) => switch (provider) {
  'quark' => '夸克',
  'uc' => 'UC',
  'baidu' => '百度',
  _ => provider,
};
