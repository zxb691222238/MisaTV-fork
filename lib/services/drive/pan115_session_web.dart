import 'quark_session.dart' show QuarkSessionResult;

/// Web 预览版不做 115 会话探测：视为「状态未知」，保留原 Cookie。
Future<QuarkSessionResult> refreshPan115Session(String cookie) async {
  return QuarkSessionResult(cookie: cookie, changed: false, valid: null);
}
