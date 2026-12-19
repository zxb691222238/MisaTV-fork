// fvp MediaInfo 的平台兼容层：Web 使用 dummy MediaInfo（无字段），
// 通过这里统一成同一组只读结构，避免播放器直接访问 Web 不存在的成员。
export 'media_info_compat_io.dart'
    if (dart.library.js_interop) 'media_info_compat_web.dart';
