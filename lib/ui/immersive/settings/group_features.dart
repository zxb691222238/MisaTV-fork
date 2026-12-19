import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_variant.dart';
import '../../../models/user_data.dart';
import '../../../state/app_state.dart';
import '../../pages/family_profiles_page.dart';
import '../../widgets/boss_key_dialog.dart';
import '../../widgets/content_filter_panel.dart';
import '../../widgets/drive_share_push.dart';
import '../../widgets/watch_party_panel.dart';
import '../immersive_settings_widgets.dart';

/// 「功能」页的分类清单。
///
/// 桌面版 `FeaturesPage` 是玻璃卡片 + `SwitchListTile` / `ListTile` 那套鼠标语言，
/// 大屏上字小、层级深。这里换成与设置页同一套 [TvItem]：一行一个条目，OK 激活。
List<TvGroup> featuresGroups(AppState app) => [
  TvGroup(
    title: '一起看',
    icon: Icons.groups_rounded,
    items: [
      TvActionItem(
        icon: Icons.groups_rounded,
        title: '打开一起看',
        hint: '通过 Syncplay 服务器跨网同步播放进度，同一房间的人一起播放 / 暂停 / 拖动',
        run: (context) => showWatchPartySheet(context, app),
      ),
    ],
  ),
  TvGroup(
    title: '推送',
    icon: Icons.send_rounded,
    items: [
      TvActionItem(
        icon: Icons.send_rounded,
        title: '推送播放',
        hint:
            '支持 HTTP(S) 视频直链、夸克 / UC / 百度网盘分享；'
            '只读分享，不转存、不写入网盘（${driveSharePushStatus(app)}）',
        run: (context) => showDriveSharePushDialog(context, app),
      ),
    ],
  ),
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
    TvGroup(
      title: '预加载下一集',
      icon: Icons.skip_next_rounded,
      items: [
        TvSwitchItem(
          icon: Icons.skip_next_rounded,
          title: '提前缓存下一集首个分片',
          hint: '需开启自动连播和边播边缓存。播放到 80% 后开始预取，仅支持 CMS 单码率 HLS 点播直链。',
          read: () => app.playerSettings.preloadNext,
          write: (v) => app.setPlayerSettings(
            app.playerSettings.copyWith(preloadNext: v),
          ),
        ),
      ],
    ),
  TvGroup(
    title: '接收设备流转',
    icon: Icons.cast_connected_rounded,
    items: [
      TvSwitchItem(
        icon: Icons.cast_connected_rounded,
        title: '允许其他设备推送到本机',
        hint: '开启后本机在局域网里可见，对方在播放器里点「流转」即可把当前这一集推过来',
        read: () => app.flowReceiveEnabled,
        write: app.setFlowReceiveEnabled,
      ),
      TvTextItem(
        icon: Icons.badge_rounded,
        title: '设备名',
        hint: '留空则使用系统主机名',
        read: () => app.syncSettings.deviceName,
        write: app.setDeviceName,
      ),
      TvInfoItem(
        icon: Icons.lan_rounded,
        title: '本机地址',
        hint: '设备发现走 UDP 9981，流转请求走局域网 HTTP',
        value: () => app.flowReceiveEnabled
            ? '${app.lanServer.port} 端口 · ${app.flowReady ? '已就绪' : '未就绪'}'
            : '接收已关闭',
      ),
    ],
  ),
  TvGroup(
    title: '内容过滤',
    icon: Icons.shield_outlined,
    items: [
      TvSwitchItem(
        icon: Icons.shield_outlined,
        title: '屏蔽 R18 / 成人内容',
        hint: '开启时必须设置关闭密码；命中关键词的条目与分类会从首页、分类与搜索结果里隐藏',
        read: () => app.contentFilter.enabled,
        write: (_) {},
        // 开启要设密码、关闭要验证密码，必须走带 context 的流程。
        run: (context, value) => toggleContentFilter(context, app, value),
      ),
      TvActionItem(
        icon: Icons.edit_note_rounded,
        title: '屏蔽关键词',
        hint: '开启过滤时修改关键词需要验证关闭密码',
        run: (context) => editContentFilterKeywords(context),
      ),
    ],
  ),
  TvGroup(
    title: '家庭档案',
    icon: Icons.family_restroom_rounded,
    items: [
      TvActionItem(
        icon: Icons.family_restroom_rounded,
        title: '成员与儿童限制',
        hint: '创建、改名、切换成员；儿童档案按分级/搜索/下载限制内容',
        run: (context) => openFamilyProfilesPage(context),
      ),
    ],
  ),
  TvGroup(
    title: '隐私与性能',
    icon: Icons.tune_rounded,
    items: [
      TvSwitchItem(
        icon: Icons.visibility_off_outlined,
        title: '无痕模式',
        hint: '所有播放都不写入观看历史、不保存断点进度；播放器内仍可对单次播放临时关闭',
        read: () => app.playerSettings.incognito,
        write: (v) =>
            app.setPlayerSettings(app.playerSettings.copyWith(incognito: v)),
      ),
      if (!kMisaTv)
        TvActionItem(
          icon: Icons.keyboard_outlined,
          title: '老板键',
          hint: isBossKeySet(app.playerSettings.bossKey)
              ? '${bossKeyLabel(app.playerSettings.bossKey)} · 暂停视频并收进托盘；沉浸观影模式下不生效'
              : '未设置 · 默认不占用任何全局热键',
          run: (context) => openBossKeySettings(context, app),
        ),
      TvSwitchItem(
        icon: Icons.speed_rounded,
        title: 'JS 蜘蛛并行（实验）',
        hint: '多 JS 源同时搜索时最多用 3 个 QuickJS 执行器；更占内存，默认关闭',
        read: () => app.playerSettings.jsWorkerPool,
        write: (v) =>
            app.setPlayerSettings(app.playerSettings.copyWith(jsWorkerPool: v)),
      ),
      TvSwitchItem(
        icon: Icons.memory_rounded,
        title: '常驻 JVM 保温（实验）',
        hint: '搜索结束后保留取数进程 2 分钟，减少再次冷启动；更占内存，默认关闭',
        read: () => app.playerSettings.keepSpiderHosts,
        write: (v) => app.setPlayerSettings(
          app.playerSettings.copyWith(keepSpiderHosts: v),
        ),
      ),
      TvStepItem(
        icon: Icons.numbers_rounded,
        title: '每个 JAR 源的常驻 JVM 上限',
        hint: '调大能减少排队，每只进程约占 16–128 MB 内存',
        read: () => app.playerSettings.spiderPoolSize,
        write: (v) => app.setPlayerSettings(
          app.playerSettings.copyWith(spiderPoolSize: v.toInt()),
        ),
        min: 1,
        max: 8,
        step: 1,
        fmt: (v) => '$v 只',
      ),
    ],
  ),
];
