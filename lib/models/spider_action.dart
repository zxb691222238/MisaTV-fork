/// 蜘蛛 `action()` 的返回值（对齐 TVBox 的 `Result.web` + `Result.msg`）。
///
/// 条目带 `action` 时点击不进详情，而是调 `spider.action(action)`：
/// 蜘蛛可以回一句提示（[msg]），也可以让宿主打开一个网页（[web]）——
/// 配置中心、网盘扫码登录页都是走这条路。
class SpiderActionResult {
  const SpiderActionResult({this.web, this.msg = ''});

  /// 要打开的页面；为空表示蜘蛛只想提示一句（或什么都没回）。
  final SpiderWeb? web;

  /// 给用户看的一句话（原生用 Toast 提示）。
  final String msg;

  bool get hasWeb => web != null;

  bool get isEmpty => web == null && msg.trim().isEmpty;
}

/// 要用内置浏览器打开的页面。
class SpiderWeb {
  const SpiderWeb({
    required this.url,
    this.mode = 'browser',
    this.cookies = const [],
  });

  final String url;

  /// `browser`（默认，页面内链接可外跳）或 `view`（独立页，不外跳）。
  final String mode;

  /// 登录完成判定：这些 cookie 全部出现且相对打开时发生变化，就自动关闭页面。
  final List<SpiderCookieRule> cookies;

  bool get isView => mode == 'view';
}

/// 一组要观察的 cookie：缺省 [url] 时用页面主地址。
class SpiderCookieRule {
  const SpiderCookieRule({required this.url, required this.keys});

  final String url;
  final List<String> keys;
}
