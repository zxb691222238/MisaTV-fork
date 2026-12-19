// 媒体库平台适配：统一导出本机实现或 Web 占位。
export 'local_media_scan_source_io.dart'
    if (dart.library.html) 'local_media_scan_source_web.dart';
