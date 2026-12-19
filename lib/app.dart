import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
// 04A：C 的家庭档案组件使用 Flutter material，与主工程 material_ui 是两套
// 同名类型；必须额外提供 Flutter 的 MaterialLocalizations，否则面板与编辑器
// 在真实窗口里会抛 “No MaterialLocalizations found”。
import 'package:flutter_localizations/flutter_localizations.dart'
    as flutter_l10n
    show GlobalMaterialLocalizations;

import 'core/app_variant.dart';
import 'core/platform/window_service.dart';
import 'core/theme/app_theme.dart';
import 'state/app_state.dart';
import 'ui/immersive/tv_assist_page.dart';
import 'ui/shell/app_shell.dart';
import 'ui/widgets/app_backdrop.dart';
import 'ui/widgets/app_title_bar.dart';

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
    : super(notifier: state);

  static AppState of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found');
    return scope!.notifier!;
  }
}

/// 是否显示自绘窗口标题栏：只在首页 / 底部导航各页显示。
///
/// 进入详情、播放器、直播播放等**带返回按钮**的二级页面时隐藏，让内容铺满整个
/// 窗口；返回上一层后自动恢复。只统计 [PageRoute]，对话框 / 底部弹层不影响。
final ValueNotifier<bool> appTitleBarVisible = ValueNotifier<bool>(true);

/// 全局 Navigator：沉浸模式的 Esc / 遥控器返回需要从任意二级页面执行返回。
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>(
  debugLabel: 'app-navigator',
);

/// 返回键分发：没有可 pop 的页面时，由 [ImmersiveShell] 退回首页 Tab。
final ValueNotifier<int> immersiveBackRequests = ValueNotifier<int>(0);

void _handleImmersiveBack() {
  final navigator = appNavigatorKey.currentState;
  if (navigator == null) return;
  if (navigator.canPop()) {
    navigator.maybePop();
    return;
  }
  immersiveBackRequests.value++;
}

class _AppTitleBarObserver extends NavigatorObserver {
  final Set<Route<dynamic>> _pages = <Route<dynamic>>{};

  void _sync() => appTitleBarVisible.value = _pages.length <= 1;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) {
      if (route.isFirst) {
        // 初始化 / 状态恢复时可能一次塞多条历史：以首条为根页面重算。
        _pages
          ..clear()
          ..add(route);
      } else {
        _pages.add(route);
      }
      _sync();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_pages.remove(route)) _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_pages.remove(route)) _sync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (oldRoute != null) _pages.remove(oldRoute);
    if (newRoute is PageRoute) _pages.add(newRoute);
    _sync();
  }
}

final NavigatorObserver _titleBarObserver = _AppTitleBarObserver();

class KniephosApp extends StatelessWidget {
  const KniephosApp({super.key, required this.state, this.rootBuilder});

  final AppState state;

  /// 根界面构造器。
  ///
  /// 默认为 [AppShell]（沉浸 + 常规双形态）。TV 精简版的入口
  /// （`main_tv.dart`）传入 `TvShell`，**并且完全不 import app_shell.dart** ——
  /// 这样六个常规页面（约 7600 行）不进编译单元，`libapp.so` 才能真的变小。
  ///
  /// 为什么不用运行时 `if (kMisaTv)`：`app_shell.dart` 一旦被 import 就会整个
  /// 编译进产物，运行时分支省不掉体积。
  final Widget Function()? rootBuilder;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: AnimatedBuilder(
        animation: state,
        builder: (context, _) {
          final seed = state.accentColor;
          return MaterialApp(
            title: 'MisaTV',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.build(
              seed, 
              Brightness.light,
              textColorPreset: state.textColorPreset,
            ),
            darkTheme: AppTheme.build(
              seed, 
              Brightness.dark,
              textColorPreset: state.textColorPreset,
            ),
            themeMode: state.themeMode,
            locale: const Locale('zh', 'CN'),
            supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              flutter_l10n.GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              // 必须用 cupertino_ui 的实现：该包定义了独立的 CupertinoLocalizations
              // 类型，flutter_localizations 的同名类与之不兼容，替换后 macOS/iOS 的
              // Cupertino 菜单会静默回落成英文默认值（见 ADR 002）。
              GlobalCupertinoLocalizations.delegate,
            ],
            // 自绘标题栏放在 Navigator 之上：页面与弹窗都不会盖住窗口按钮。
            // 背景用 CustomPaint 直接画在内容之下（同一绘制层），见 AppBackdropPainter 注释。
            navigatorObservers: [_titleBarObserver],
            navigatorKey: appNavigatorKey,
            builder: (context, child) {
              final theme = Theme.of(context);
              Widget frame = CustomPaint(
                painter: AppBackdropPainter(
                  dark: theme.brightness == Brightness.dark,
                ),
                child: Column(
                  children: [
                    ValueListenableBuilder<bool>(
                      valueListenable: appTitleBarVisible,
                      builder: (context, visible, _) =>
                          visible &&
                              !state.playerSettings.immersiveMode &&
                              !kMisaTv
                          ? const AppTitleBar()
                          : const SizedBox.shrink(),
                    ),
                    Expanded(child: child ?? const SizedBox.shrink()),
                  ],
                ),
              );
              if (state.playerSettings.immersiveMode || kMisaTv) {
                // 大屏模式：Esc / 遥控器返回先 pop 二级页面，根页面交给外壳回首页。
                // TV 版整包只有沉浸界面，必须同样拿到全局返回键。
                frame = CallbackShortcuts(
                  bindings: <ShortcutActivator, VoidCallback>{
                    const SingleActivator(
                      LogicalKeyboardKey.escape,
                      includeRepeats: false,
                    ): _handleImmersiveBack,
                    const SingleActivator(
                      LogicalKeyboardKey.browserBack,
                      includeRepeats: false,
                    ): _handleImmersiveBack,
                    const SingleActivator(
                      LogicalKeyboardKey.gameButtonB,
                      includeRepeats: false,
                    ): _handleImmersiveBack,
                  },
                  child: frame,
                );
              }

              if ((state.fontScale - 1.0).abs() > 0.001) {
                frame = MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: TextScaler.linear(state.fontScale),
                  ),
                  child: frame,
                );
              }
              // 已连接手机协助时，顶层显示“仍在被控制 + 本机结束”入口；
              // 面板在前台或未连接时该层为零尺寸，不影响其它页面布局。
              final layered = Stack(
                fit: StackFit.expand,
                children: [frame, const TvAssistControlBanner()],
              );
              return windowFrame(layered);
            },
            home: rootBuilder?.call() ?? const AppShell(),
          );
        },
      ),
    );
  }
}
