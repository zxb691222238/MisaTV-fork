import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/net/proxy_runtime.dart';
import '../../../models/player_fit.dart';
import '../../../models/user_data.dart';
import '../../../state/app_state.dart';
import '../immersive_settings_widgets.dart';

/// 「画面与网络」分类：画面比例、默认播放器、网络代理。
TvGroup pictureNetworkGroup(AppState app) => TvGroup(
  title: '画面与网络',
  icon: Icons.aspect_ratio_rounded,
  items: [
    TvChoiceItem<String>(
      icon: Icons.aspect_ratio_rounded,
      title: '画面比例',
      read: () => normalizePlayerFit(app.playerSettings.fit).name,
      write: (v) => app.setPlayerSettings(app.playerSettings.copyWith(fit: v)),
      options: [
        for (final fit in playerFits) (label: fit.label, value: fit.name),
      ],
    ),
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
      TvChoiceItem<String>(
        icon: Icons.play_circle_outline_rounded,
        title: '默认播放器',
        hint: '详情页点播放时优先使用的播放器',
        read: () => app.playerSettings.defaultPlayer,
        write: (v) => app.setPlayerSettings(
          app.playerSettings.copyWith(defaultPlayer: v),
        ),
        options: [
          (label: '内置播放器', value: kDefaultPlayerBuiltin),
          (label: 'Yaozhi MPV', value: kDefaultPlayerYaozhiMpv),
          for (final entry in app.playerSettings.externalPlayers)
            (label: entry.name, value: kDefaultPlayerCustomPrefix + entry.path),
        ],
      ),
    TvInfoItem(
      icon: Icons.vpn_lock_outlined,
      title: '当前网络',
      hint: '实际生效的上游；跟随系统代理时能看到解析到的地址',
      value: () => ProxyRuntime.instance.summary,
    ),
    TvChoiceItem<String>(
      icon: Icons.settings_ethernet_rounded,
      title: '代理模式',
      hint: 'Dart、JVM、Python 的网络都走同一个本机桥',
      read: () => app.proxy.valid
          ? 'manual'
          : (app.proxy.followSystem ? 'system' : 'direct'),
      write: (mode) => app.setProxy(
        mode == 'manual'
            ? app.proxy.copyWith(enabled: true, followSystem: false)
            : mode == 'system'
            ? app.proxy.copyWith(enabled: false, followSystem: true)
            : app.proxy.copyWith(enabled: false, followSystem: false),
      ),
      options: const [
        (label: '直连', value: 'direct'),
        (label: '跟随系统', value: 'system'),
        (label: '手动代理', value: 'manual'),
      ],
    ),
    if (app.proxy.enabled) ...[
      TvChoiceItem<String>(
        icon: Icons.lan_outlined,
        title: '代理类型',
        read: () => app.proxy.type,
        write: (v) => app.setProxy(app.proxy.copyWith(type: v)),
        options: const [
          (label: 'HTTP', value: 'http'),
          (label: 'SOCKS5', value: 'socks5'),
        ],
      ),
      TvTextItem(
        icon: Icons.dns_outlined,
        title: '代理地址',
        read: () => app.proxy.host,
        write: (v) => app.setProxy(app.proxy.copyWith(host: v)),
      ),
      TvStepItem(
        icon: Icons.numbers_rounded,
        title: '代理端口',
        read: () => app.proxy.port,
        write: (v) => app.setProxy(app.proxy.copyWith(port: v.toInt())),
        min: 1,
        max: 65535,
        step: 1,
        fmt: (v) => '$v',
      ),
      TvTextItem(
        icon: Icons.person_outline_rounded,
        title: '代理账号',
        hint: '留空表示不需要认证',
        read: () => app.proxy.username,
        write: (v) => app.setProxy(app.proxy.copyWith(username: v)),
      ),
      TvTextItem(
        icon: Icons.lock_outline_rounded,
        title: '代理密码',
        read: () => app.proxy.password,
        write: (v) => app.setProxy(app.proxy.copyWith(password: v)),
        obscure: true,
      ),
    ],
  ],
);
