// MISA-06-01 手机协助电视：B 的本机配对服务入口。
//
// IO 平台使用真实本机 HTTP 服务；Web 预览平台导出可构建的降级桩，
// 调用 start 时抛出可读提示，不影响 Web 构建。
export 'tv_assist_service_io.dart'
    if (dart.library.js_interop) 'tv_assist_service_web.dart';
