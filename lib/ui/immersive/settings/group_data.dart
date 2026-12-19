import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/logging/app_log.dart';
import '../../../services/fonts/hero_fonts.dart';
import '../../../services/relay/local_relay.dart';
import '../../../services/playback/cache_download_identity.dart';
import '../../../services/tv_file_store.dart';
import '../../../state/app_state.dart';
import '../../widgets/play_diagnosis_panel.dart';
import '../../widgets/backup_restore_flow.dart';
import '../../widgets/uc_tv_login_dialog.dart';
import '../../widgets/xunlei_login_dialog.dart';
import '../../pages/downloads_page.dart';
import '../../pages/media_library_page.dart';
import '../../pages/sync_page.dart';
import '../../pages/video_downloads_page.dart';
import '../immersive_picker.dart';
import '../immersive_settings_widgets.dart';

/// 「网盘与下载」分类。
///
/// 网盘登录在桌面版是账号密码 / Cookie 表单，遥控器上没法填；这里统一走扫码
/// 弹窗（[showUcTvLoginDialog]）。磁力下载目录从系统目录选择器改成直接输入路径。
TvGroup driveGroup(AppState app) => TvGroup(
  title: '网盘与下载',
  icon: Icons.cloud_download_outlined,
  items: [
    TvActionItem(
      icon: Icons.download_done_rounded,
      title: '下载管理',
      hint: '播放器下载的视频与边播缓存；支持暂停 / 继续 / 删除',
      run: (context) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => VideoDownloadsPage(
            cache: LocalRelay.instance.streamCache,
            identityForEntry: (entry) => cacheEntryDownloadIdentity(
              memberId: app.activeViewerId.value,
              subscriptionId: app.activeProfileId ?? '',
              cacheKey: entry.key,
            ),
            titleForEntry: cacheEntryDownloadTitle,
          ),
        ),
      ),
    ),
    TvActionItem(
      icon: Icons.download_outlined,
      title: 'aria2 下载',
      hint: '磁力 / 直链任务队列',
      enabled: () => app.downloadManager.available,
      run: (context) => Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const DownloadsPage())),
    ),
    TvActionItem(
      icon: Icons.video_library_outlined,
      title: '媒体库',
      hint: 'Emby / Jellyfin · 本地视频',
      run: (context) => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const MediaLibraryPage())),
    ),
    TvActionItem(
      icon: Icons.sync_rounded,
      title: '多端同步',
      hint: 'WebDAV / 局域网同步历史、收藏与片头片尾',
      run: (context) =>
          Navigator.of(context)
              .push(MaterialPageRoute<void>(builder: (_) => const SyncPage())),
    ),
    TvActionItem(
      icon: Icons.cloud_outlined,
      title: '网盘账户',
      hint: '扫码登录 UC 云盘；其它网盘的 Cookie 登录请在桌面端完成',
      run: (context) async {
        await showUcTvLoginDialog(context);
      },
    ),
    TvActionItem(
      icon: Icons.cloud_download_outlined,
      title: '迅雷云盘',
      hint: app.xunleiAccount.loggedIn
          ? '${app.xunleiAccount.displayName} · 磁力优先走云端离线下载'
          : '未登录；支持账号密码（含短信验证）或刷新令牌',
      run: (context) async {
        await showXunleiLoginDialog(context, app);
      },
    ),
    TvSwitchItem(
      icon: Icons.bolt_outlined,
      title: '磁力优先使用迅雷云盘',
      hint: '先提交到云端离线下载；未登录、关闭或失败时自动回退 aria2',
      read: () => app.xunleiAccount.enabled,
      write: app.setXunleiEnabled,
    ),
    TvTextItem(
      icon: Icons.folder_open_rounded,
      title: '磁力下载位置',
      hint: '留空则使用默认目录（应用数据目录/bt）',
      read: () => app.playerSettings.magnetDownloadDir,
      write: (v) => app.setPlayerSettings(
        app.playerSettings.copyWith(magnetDownloadDir: v),
      ),
    ),
    TvInfoItem(
      icon: Icons.storage_outlined,
      title: 'WebDAV 服务器',
      hint: '增删改服务器请在桌面端完成',
      value: () => '${app.davService.servers.length} 个',
    ),
  ],
);

/// 「数据」分类：备份 / 片头片尾 / 清空 / 日志。
///
/// 导入导出不再弹系统文件选择器：导出直接写进应用数据目录的 `exports/` 并把
/// 路径报给用户，导入从同一个目录里列文件让用户选。
TvGroup dataGroup(AppState app) => TvGroup(
  title: '数据',
  icon: Icons.storage_rounded,
  items: [
    if (!kIsWeb) ...[
      TvActionItem(
        icon: Icons.backup_outlined,
        title: '导出设置备份',
        hint: '订阅、收藏、历史、播放设置与网盘 Cookie（备份文件为明文）',
        run: (context) async {
          try {
            final text = const JsonEncoder.withIndent('  ')
                .convert(app.buildBackupData());
            final path = await exportTextFile(
              _stampName('misatv-backup'),
              text,
            );
            if (context.mounted) _snack(context, '设置备份已保存到 $path');
          } catch (e) {
            if (context.mounted) _snack(context, '导出备份失败：$e');
          }
        },
      ),
      TvActionItem(
        icon: Icons.settings_backup_restore_rounded,
        title: '导入设置备份',
        hint: '从导出目录里选一份备份；会覆盖当前数据',
        run: (context) async {
          final picked = await _pickExportFile(
            context,
            title: '导入设置备份',
            suffix: '.json',
          );
          if (picked == null) return;
          final text = await readTextFile(picked);
          if (text == null) {
            if (context.mounted) _snack(context, '读取备份失败');
            return;
          }
          if (!context.mounted) return;
          final result = await restoreBackupImmersive(
            context,
            app,
            rawText: text,
          );
          if (context.mounted) _snack(context, result.message);
        },
      ),
      TvActionItem(
        icon: Icons.monitor_heart_outlined,
        title: '近期线路质量',
        hint: '本次运行内最近线路样本；按成员隔离，仅当前窗口',
        run: (context) =>
            showRecentLineStatsDialog(context, memberKey: app.activeMemberKey),
      ),
      TvActionItem(
        icon: Icons.content_cut_rounded,
        title: '导出片头片尾',
        hint: '${app.skipSegments.length} 条记录（JSON，可分享给其他设备）',
        enabled: () => app.skipSegments.isNotEmpty,
        run: (context) async {
          final path = await exportTextFile(
            'misatv-skip-segments.json',
            app.skipSegmentsJson(),
          );
          if (context.mounted) _snack(context, '已导出：$path');
        },
      ),
      TvActionItem(
        icon: Icons.file_download_outlined,
        title: '导入片头片尾',
        hint: '合并 JSON 记录；同键以导入文件为准',
        run: (context) async {
          final picked = await _pickExportFile(
            context,
            title: '导入片头片尾',
            suffix: '.json',
          );
          if (picked == null) return;
          final text = await readTextFile(picked);
          if (text == null) {
            if (context.mounted) _snack(context, '读取文件失败');
            return;
          }
          try {
            final count = await app.importSkipSegmentsJson(text);
            if (context.mounted) _snack(context, '已导入 $count 条片头片尾记录');
          } catch (e) {
            if (context.mounted) _snack(context, '导入失败：$e');
          }
        },
      ),
      TvActionItem(
        icon: Icons.clear_all_rounded,
        title: '清空片头片尾',
        hint: '${app.skipSegments.length} 条记录',
        destructive: true,
        enabled: () => app.skipSegments.isNotEmpty,
        run: (context) async {
          final ok = await showImmersiveConfirm(
            context,
            title: '清空全部片头片尾记录？',
            message: '此操作不可恢复',
            confirmLabel: '清空',
            destructive: true,
          );
          if (ok) await app.clearSkipSegments();
        },
      ),
      TvActionItem(
        icon: Icons.fact_check_outlined,
        title: '导出源审计报告',
        hint: '把最近一次审计结果写成文本文件',
        enabled: () => app.auditResults.isNotEmpty,
        run: (context) async {
          final path = await exportTextFile(
            'misatv-source-audit.txt',
            app.auditReportText(),
          );
          if (context.mounted) _snack(context, '已导出：$path');
        },
      ),
    ],
    TvActionItem(
      icon: Icons.history_rounded,
      title: '清空观看历史',
      hint: '${app.history.where(app.familyAllowsHistory).length} 条记录',
      destructive: true,
      enabled: () => app.history.any(app.familyAllowsHistory),
      run: (context) async {
        final ok = await showImmersiveConfirm(
          context,
          title: app.familyRestrictedActive ? '清空可见的观看历史？' : '清空全部观看历史？',
          message: app.familyRestrictedActive
              ? '只删除当前档案可见的记录，受限记录保留'
              : '此操作不可恢复',
          confirmLabel: '清空',
          destructive: true,
        );
        if (!ok) return;
        // 逐条删除可见记录，受限内容不因计数隐藏而被连带清除。
        for (final item
            in app.history
                .where(app.familyAllowsHistory)
                .toList(growable: false)) {
          await app.removeHistory(item.key);
        }
      },
    ),
    TvActionItem(
      icon: Icons.favorite_border_rounded,
      title: '清空收藏',
      hint: '${app.favorites.where(app.familyAllowsFavorite).length} 条收藏',
      destructive: true,
      enabled: () => app.favorites.any(app.familyAllowsFavorite),
      run: (context) async {
        final ok = await showImmersiveConfirm(
          context,
          title: app.familyRestrictedActive ? '清空可见的收藏？' : '清空全部收藏？',
          message: app.familyRestrictedActive
              ? '只删除当前档案可见的收藏，受限条目保留'
              : '此操作不可恢复',
          confirmLabel: '清空',
          destructive: true,
        );
        if (!ok) return;
        for (final item
            in app.favorites
                .where(app.familyAllowsFavorite)
                .toList(growable: false)) {
          await app.removeFavorite(item.key);
        }
      },
    ),
    TvActionItem(
      icon: Icons.search_off_rounded,
      title: '清空搜索历史',
      hint: '${app.searchHistory.length} 条关键词',
      destructive: true,
      enabled: () => app.searchHistory.isNotEmpty,
      run: (context) => app.clearSearchHistory(),
    ),
    TvInfoItem(
      icon: Icons.folder_open_rounded,
      title: '运行日志',
      hint: '日志目录；导出与查看请在桌面端完成',
      value: () => AppLog.directory.isEmpty ? '不写本地日志' : '已启用',
    ),
  ],
);

/// 「运行时组件」分类：只展示状态。
///
/// MPV / 字体包的下载安装是桌面端的长流程（进度条、目录选择），遥控器上体验很差，
/// 这里只把状态摆出来，安装入口留在桌面设置页。
TvGroup runtimeGroup(AppState app) => TvGroup(
  title: '运行时组件',
  icon: Icons.memory_rounded,
  items: [
    TvInfoItem(
      icon: Icons.memory_rounded,
      title: 'JVM 取数进程',
      hint: 'JAR 蜘蛛源用；随包内置',
      value: () => (app.jarReady ? '就绪' : '未就绪'),
    ),
    TvInfoItem(
      icon: Icons.font_download_outlined,
      title: '沉浸标题字体',
      hint: '按地区与类型自动匹配；安装请在桌面端完成',
      value: () => HeroFontService.instance.supported
          ? '${HeroFontService.instance.installedCount}/${heroFontPacks.length}'
          : '不支持',
    ),
    TvActionItem(
      icon: Icons.extension_outlined,
      title: '网盘下载支持库',
      hint: '在浏览器中打开 123 云盘分享页（提取码 Misa）',
      run: (context) async {
        await launchUrl(
          Uri.parse(
            'https://1824896562.share.123pan.cn/123pan/syh2jv-j1p6h?pwd=Misa#',
          ),
        );
      },
    ),
  ],
);

/// 从导出目录里选一个文件：没有可选项时直接提示，不弹空面板。
Future<String?> _pickExportFile(
  BuildContext context, {
  required String title,
  required String suffix,
}) async {
  final files = await listExportFiles(suffix);
  if (!context.mounted) return null;
  if (files.isEmpty) {
    _snack(context, '导出目录里还没有 $suffix 文件');
    return null;
  }
  return showImmersivePicker<String>(
    context,
    title: title,
    options: [for (final file in files) (label: file.name, value: file.path)],
  );
}

String _stampName(String prefix) {
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  return '$prefix-${now.year}${two(now.month)}${two(now.day)}-'
      '${two(now.hour)}${two(now.minute)}.json';
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
}
