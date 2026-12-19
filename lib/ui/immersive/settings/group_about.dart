import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/app_version.dart';
import '../../../services/update/update_service.dart';
import '../../../state/app_state.dart';
import '../../widgets/special_thanks.dart';
import '../../widgets/update_dialog.dart';
import '../immersive_settings_widgets.dart';
import '../immersive_tokens.dart';
import '../immersive_widgets.dart';

/// 「关于」分类：版本信息与检查更新。
///
/// 桌面设置页把这两项和版本说明放在一张常驻展开的卡片里；大屏上只保留
/// 「能操作」的条目，版本号直接显示在行右侧。
TvGroup aboutGroup(AppState app) => TvGroup(
  title: '关于',
  icon: Icons.info_outline_rounded,
  items: [
    TvInfoItem(
      icon: Icons.verified_outlined,
      title: '当前版本',
      hint: 'MisaTV · 基于 TVBox / CatVod 生态的本地优先客户端',
      value: () => 'v$kAppVersion',
    ),
    TvActionItem(
      icon: Icons.system_update_alt_rounded,
      title: '检查更新',
      hint: '有新版本会显示更新内容',
      run: (context) async {
        _snack(context, '正在检查更新…');
        final release = await UpdateService().check();
        if (!context.mounted) return;
        if (release == null) {
          _snack(context, '已经是最新版本（v$kAppVersion）');
          return;
        }
        await showUpdateDialog(context, release);
      },
    ),
    TvActionItem(
      icon: Icons.public_rounded,
      title: '官方网站',
      run: (context) async {
        await launchUrl(Uri.parse('https://github.com/yagami-hue/MisaTV'));
      },
    ),
    TvActionItem(
      icon: Icons.groups_rounded,
      title: '官方群组',
      run: (context) async {
        await launchUrl(Uri.parse('https://t.me/MisaTV1'));
      },
    ),
    TvActionItem(
      icon: Icons.favorite_outline_rounded,
      title: '特别鸣谢',
      hint: 'GitHub 上本项目的贡献者 · 排名不分先后',
      run: (context) => showSpecialThanksSheet(context),
    ),
  ],
);

/// 「特别鸣谢」弹层：贡献者头像墙，遥控器方向键可逐个聚焦、OK 打开主页。
Future<void> showSpecialThanksSheet(BuildContext context) {
  final theme = Theme.of(context);
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => Theme(
      data: theme,
      child: AlertDialog(
        backgroundColor: ImmersiveTokens.surface1,
        content: SizedBox(
          width: 640,
          child: SingleChildScrollView(
            child: SpecialThanksSection(
              avatarSize: 44,
              itemWrapper: (context, onTap, child) => ImmersiveFocusable(
                onTap: onTap,
                builder: (context, active) => Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: active
                          ? ImmersiveTokens.focusRing(theme.colorScheme.primary)
                          : Colors.transparent,
                      width: active ? ImmersiveTokens.ringWidth : 1,
                    ),
                  ),
                  child: child,
                ),
              ),
            ),
          ),
        ),
        actions: [
          TvDialogButton(
            label: '关闭',
            autofocus: true,
            onTap: () => Navigator.of(dialogContext).pop(),
          ),
        ],
      ),
    ),
  );
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
