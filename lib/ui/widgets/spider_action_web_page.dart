import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../core/app_variant.dart';
import '../../core/logging/app_log.dart';
import '../../core/logging/log_redact.dart';
import '../../models/spider_action.dart';
import '../immersive/immersive_tokens.dart';
import '../immersive/tv_keys.dart';

const _desktopUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

/// 打开蜘蛛返回的原生配置页（TVBox 的 `Result.web`）。
///
/// 返回 true 表示页面里完成了登录（cookie 规则命中，页面自动关闭），
/// false 表示用户自己关掉了。
Future<bool> openSpiderActionWeb(
  BuildContext context,
  SpiderWeb web, {
  String title = '配置中心',
}) async {
  final completed = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => SpiderActionWebPage(web: web, title: title),
    ),
  );
  return completed ?? false;
}

/// 蜘蛛配置页：内置浏览器 + cookie 完成检测。
///
/// 对齐原生 TVBox 的 `WebActivity`：
///   · 打开时记录每个 cookie 规则的初值，每秒轮询「同源 + keys 全部非空且
///     相对初值有变化」→ 命中即自动关闭（登录完成）；
///   · `tv-spider://close` 关闭页面；
///   · 页面若定义了 `window.spiderBack()`，返回键先交给它；
///   · `mode=view` 时不外跳（非 http(s) 导航一律拦掉）。
class SpiderActionWebPage extends StatefulWidget {
  const SpiderActionWebPage({
    super.key,
    required this.web,
    this.title = '配置中心',
  });

  final SpiderWeb web;
  final String title;

  @override
  State<SpiderActionWebPage> createState() => _SpiderActionWebPageState();
}

class _SpiderActionWebPageState extends State<SpiderActionWebPage> {
  InAppWebViewController? _controller;
  Timer? _poll;
  bool _checking = false;
  bool _done = false;
  String? _error;
  String _pageUrl = '';

  /// 规则地址 → 打开时的 cookie 初值。
  final Map<String, Map<String, String>> _snapshot = {};

  @override
  void initState() {
    super.initState();
    _pageUrl = widget.web.url;
    unawaited(_startWatch());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _startWatch() async {
    for (final rule in widget.web.cookies) {
      _snapshot[rule.url] = await _readCookies(rule.url);
    }
    if (!mounted || widget.web.cookies.isEmpty) return;
    _poll = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_checkCookies()),
    );
  }

  Future<Map<String, String>> _readCookies(String url) async {
    try {
      final cookies = await CookieManager.instance().getCookies(
        url: WebUri(url),
      );
      return {
        for (final cookie in cookies)
          if (cookie.name.trim().isNotEmpty)
            cookie.name: cookie.value?.toString() ?? '',
      };
    } catch (_) {
      // 单个域名读取失败不影响其它规则。
      return const {};
    }
  }

  static bool _sameOrigin(String a, String b) {
    final left = Uri.tryParse(a);
    final right = Uri.tryParse(b);
    if (left == null || right == null) return false;
    return left.scheme == right.scheme &&
        left.host == right.host &&
        left.port == right.port;
  }

  Future<void> _checkCookies() async {
    if (_done || _checking || !mounted) return;
    _checking = true;
    try {
      // 原生是 anyMatch：任一规则命中即视为登录完成。
      for (final rule in widget.web.cookies) {
        if (!_sameOrigin(rule.url, _pageUrl)) continue;
        final current = await _readCookies(rule.url);
        final initial = _snapshot[rule.url] ?? const <String, String>{};
        final ready = rule.keys.every((key) => (current[key] ?? '').isNotEmpty);
        final changed = rule.keys.any(
          (key) => (current[key] ?? '') != (initial[key] ?? ''),
        );
        if (ready && changed) {
          AppLog.i('spider-action', '配置页登录完成 ${redactUrl(_pageUrl)}');
          _finish(true);
          return;
        }
      }
    } finally {
      _checking = false;
    }
  }

  void _finish(bool completed) {
    if (_done) return;
    _done = true;
    _poll?.cancel();
    if (!mounted) return;
    Navigator.of(context).pop(completed);
  }

  Future<bool> _trySpiderBack() async {
    final controller = _controller;
    if (controller == null) return false;
    try {
      final handled = await controller.evaluateJavascript(
        source:
            '(() => { if (typeof window.spiderBack !== "function") return false;'
            ' window.spiderBack(); return true; })()',
      );
      return handled == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _handleBack() async {
    if (_done) return;
    if (await _trySpiderBack()) return;
    final controller = _controller;
    if (controller != null) {
      try {
        if (await controller.canGoBack()) {
          await controller.goBack();
          return;
        }
      } catch (_) {
        // 拿不到历史时按「直接关闭」处理。
      }
    }
    _finish(false);
  }

  Future<void> _reload() async {
    setState(() => _error = null);
    await _controller?.reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (tvIntentOf(event.logicalKey, tvSemantics: true) != TvIntent.back) {
          return KeyEventResult.ignored;
        }
        unawaited(_handleBack());
        return KeyEventResult.handled;
      },
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_handleBack());
        },
        child: Scaffold(
          backgroundColor: kMisaTv
              ? ImmersiveTokens.surface1
              : theme.scaffoldBackgroundColor,
          body: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                  child: Row(
                    children: [
                      Icon(
                        Icons.tune_rounded,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.title,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              widget.web.cookies.isEmpty
                                  ? '在页面里完成操作后手动关闭'
                                  : '登录完成后会自动关闭',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurface.withValues(
                                  alpha: 0.65,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭',
                        onPressed: () => _finish(false),
                        icon: const Icon(Icons.close_rounded, size: 20),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: InAppWebView(
                          initialUrlRequest: URLRequest(
                            url: WebUri(widget.web.url),
                          ),
                          initialSettings: InAppWebViewSettings(
                            javaScriptEnabled: true,
                            supportMultipleWindows: false,
                            userAgent: _desktopUserAgent,
                            useWideViewPort: true,
                            loadWithOverviewMode: true,
                            supportZoom: true,
                            builtInZoomControls: true,
                            displayZoomControls: false,
                          ),
                          onWebViewCreated: (controller) =>
                              _controller = controller,
                          // Windows 插件 0.6.0 的权限回调不判空，Dart 返回 null 会闪退。
                          onPermissionRequest: (controller, request) async =>
                              PermissionResponse(
                                action: PermissionResponseAction.DENY,
                              ),
                          shouldOverrideUrlLoading:
                              (controller, navigationAction) async {
                                final url =
                                    navigationAction.request.url?.toString() ??
                                    '';
                                if (url.startsWith('tv-spider://close')) {
                                  _finish(false);
                                  return NavigationActionPolicy.CANCEL;
                                }
                                if (widget.web.isView) {
                                  final scheme =
                                      Uri.tryParse(url)?.scheme.toLowerCase() ??
                                      '';
                                  if (scheme != 'http' && scheme != 'https') {
                                    return NavigationActionPolicy.CANCEL;
                                  }
                                }
                                return NavigationActionPolicy.ALLOW;
                              },
                          onLoadStart: (controller, url) {
                            if (url != null) _pageUrl = url.toString();
                          },
                          onLoadStop: (controller, url) async {
                            if (url != null) _pageUrl = url.toString();
                          },
                          onReceivedError: (controller, request, error) {
                            if (request.isForMainFrame ?? false) {
                              setState(() => _error = error.description);
                            }
                          },
                        ),
                      ),
                      if (_error != null)
                        Positioned.fill(
                          child: ColoredBox(
                            color: theme.colorScheme.surface,
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.cloud_off_rounded,
                                      size: 40,
                                      color: theme.colorScheme.error,
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      '网页加载失败',
                                      style: theme.textTheme.titleSmall,
                                    ),
                                    const SizedBox(height: 6),
                                    Text(
                                      _error!,
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    const SizedBox(height: 16),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        FilledButton.tonal(
                                          onPressed: _reload,
                                          child: const Text('重试'),
                                        ),
                                        const SizedBox(width: 12),
                                        OutlinedButton(
                                          onPressed: () => _finish(false),
                                          child: const Text('关闭'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
